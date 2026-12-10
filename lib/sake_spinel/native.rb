# frozen_string_literal: true

require_relative "../sake_cellar/schema"
require_relative "pg_query_parser"
require_relative "pg_executor"

module SakeSpinel
  # Builds the SQLQL engine out of compiled parts only, so that every call the
  # engine makes on its parser and its executor is one Spinel resolves at
  # compile time.
  module Native
    def self.build_executor(read_url, write_url, statement_timeout_ms)
      PgExecutor.new(read_url: read_url, write_url: write_url, statement_timeout_ms: statement_timeout_ms)
    end

    def self.build_listener(url, channel)
      PgListener.new(url: url, channel: channel)
    end

    def self.build_engine(executor, command_registry, max_rows)
      SQLQL::Core::Engine.new(
        schema: SakeCellar::Schema.build,
        parser: PgQueryParser.new,
        executor: executor,
        command_registry: command_registry,
        max_rows: max_rows
      )
    end

    # The two methods below are type witnesses. The server does not call
    # them. Spinel takes the type of a parameter from the calls it compiles,
    # and the server makes each command request in the interpreter, so the
    # native part alone has no call that shows these two types:
    # - The request of Engine#execute_command. The command handlers of SQLQL
    #   have a method `execute_command` too, with keywords, and Spinel takes
    #   the request for the Hash of those keywords. `run_command` is a call
    #   with the types written out.
    # - The arguments of a command as they come out of JSON: a Hash with
    #   String keys and values of any type. `witness_args` makes one.
    # - The claims of a verified JWT and the claims a trust rule matches
    #   (Cloudflare Access): Hashes with String keys too. `witness_claims`
    #   makes them.
    #: (SQLQL::Core::Engine, SQLQL::Core::CommandRequest) -> SQLQL::Core::CommandResponse
    def self.run_command(engine, request)
      engine.execute_command(request)
    end

    def self.witness_args
      args = { "id" => 1, "text" => "x", "ratio" => 1.5, "flag" => true, "none" => nil }
      SQLQL::Core::CommandRequest.new(
        name: "witness", args: args, context: { user: "x" }, role: "admin", actor: "x",
        why: "x", request_id: "x", confirmation_token: "x"
      )
    end

    def self.witness_claims
      rule = SQLQL::Core::TrustRule.new(
        issuer: "x", audience: "x", role: "x", match: { "email" => ["x"], "sub" => "x" },
        actor_claim: "email", auth_method: :cloudflare_access
      )
      payload = { "iss" => "x", "aud" => ["x"], "exp" => 1, "ratio" => 1.5, "flag" => true, "none" => nil }
      claims = SQLQL::Core::VerifiedClaims.new(
        issuer: "x", subject: "x", audience: payload["aud"], claims: payload, expires_at: payload["exp"]
      )
      SQLQL::Core::TrustPolicy.new(rules: [rule]).resolve(claims)
    end
  end
end
