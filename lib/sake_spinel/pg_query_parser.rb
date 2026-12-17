# frozen_string_literal: true

require "json"
require_relative "../../vendor/sqlql/lib/sqlql/core/parser"

module SakeSpinel
  # libpg_query bound through Spinel FFI. `pg_query_parse` returns a struct by
  # value, so a small C adapter turns it into one C string: the JSON parse tree,
  # or "!" followed by the parser's error message.
  module LibPgQuery
    # The first one that is there: the build of bin/build-libpg-query, the
    # Homebrew package, a system install.
    ffi_lib [
      File.expand_path("../../vendor/libpg_query/libpg_query.a", __dir__),
      "/opt/homebrew/opt/libpg_query/lib/libpg_query.dylib",
      "/usr/local/lib/libpg_query.so",
      "pg_query"
    ]
    ffi_source <<~C
      /* The declarations of pg_query.h that the adapter uses, so the build
         needs the library and no header search path. */
      typedef struct { char *message; char *funcname; char *filename; int lineno; int cursorpos; char *context; } PgQueryError;
      typedef struct { char *parse_tree; char *stderr_buffer; PgQueryError *error; } PgQueryParseResult;
      extern PgQueryParseResult pg_query_parse(const char *input);
      extern void pg_query_free_parse_result(PgQueryParseResult result);
      #include <stdlib.h>
      #include <string.h>
      static __thread char *sake_pgq_last = NULL;
      const char *sake_pgq_parse_json(const char *sql) {
        PgQueryParseResult r = pg_query_parse(sql);
        free(sake_pgq_last);
        if (r.error != NULL) {
          const char *msg = r.error->message != NULL ? r.error->message : "parse error";
          size_t n = strlen(msg);
          sake_pgq_last = malloc(n + 2);
          sake_pgq_last[0] = '!';
          memcpy(sake_pgq_last + 1, msg, n + 1);
        } else {
          sake_pgq_last = strdup(r.parse_tree != NULL ? r.parse_tree : "{}");
        }
        pg_query_free_parse_result(r);
        return sake_pgq_last;
      }
    C
    ffi_func :sake_pgq_parse_json, [:str], :str
  end

  # Same contract as SQLQL::Adapters::PgQuery::Parser (the CRuby `pg_query` gem
  # adapter), built on the JSON parse tree of libpg_query instead of protobuf.
  class PgQueryParser
    def parse(sql)
      out = LibPgQuery.sake_pgq_parse_json(sql)
      if out.start_with?("!")
        raise SQLQL::Core::Parser::ParseError, out[1, out.length - 1]
      end

      tree = JSON.parse(out)
      stmts = tree.is_a?(Hash) && tree["stmts"].is_a?(Array) ? tree["stmts"] : []
      root = stmts.empty? ? nil : build_stmt_node(stmts[0]["stmt"])

      SQLQL::Core::Parser::ParsedQuery.new(statement_count: stmts.length, root: root)
    end

    private

    def build_stmt_node(stmt_hash)
      if stmt_hash.is_a?(Hash) && stmt_hash.key?("SelectStmt")
        build_select_node(stmt_hash["SelectStmt"])
      else
        SQLQL::Core::Parser::SelectNode.new(select: false)
      end
    end

    def build_select_node(select_hash)
      with_clause = select_hash["withClause"]
      recursive_cte = with_clause.is_a?(Hash) && with_clause["recursive"] == true

      cte_defs = []
      if with_clause.is_a?(Hash) && with_clause["ctes"].is_a?(Array)
        with_clause["ctes"].each do |cte_entry|
          cte = cte_entry.is_a?(Hash) ? cte_entry["CommonTableExpr"] : nil
          next unless cte.is_a?(Hash)

          name = cte["ctename"]
          next if name.nil?

          query_node = cte.key?("ctequery") ? build_stmt_node(cte["ctequery"]) : nil
          cte_defs << SQLQL::Core::Parser::CteDef.new(name: name, query: query_node)
        end
      end

      table_refs = []
      column_refs = []
      select_targets = extract_select_targets(select_hash["targetList"])
      children = []

      select_hash.each do |key, val|
        next if key == "withClause"

        if (key == "larg" || key == "rarg") && val.is_a?(Hash)
          children << build_select_node(val)
        else
          walk_body(val, table_refs, column_refs, children)
        end
      end

      SQLQL::Core::Parser::SelectNode.new(
        select: true,
        recursive_cte: recursive_cte,
        cte_defs: cte_defs,
        table_refs: table_refs,
        column_refs: column_refs,
        select_targets: select_targets,
        children: children
      )
    end

    def walk_body(node, table_refs, column_refs, children)
      if node.is_a?(Hash)
        if node.key?("SelectStmt")
          children << build_select_node(node["SelectStmt"])
        elsif node.key?("RangeVar")
          rv = node["RangeVar"]
          if rv.is_a?(Hash) && !rv["relname"].nil?
            alias_hash = rv["alias"]
            alias_name = alias_hash.is_a?(Hash) ? alias_hash["aliasname"] : nil
            table_refs << SQLQL::Core::Parser::TableRef.new(
              name: rv["relname"],
              schema: rv["schemaname"],
              alias_name: alias_name
            )
          end
        elsif node.key?("ColumnRef")
          extract_column_ref(node["ColumnRef"], column_refs)
        else
          node.each_value { |v| walk_body(v, table_refs, column_refs, children) }
        end
      elsif node.is_a?(Array)
        node.each { |v| walk_body(v, table_refs, column_refs, children) }
      end
    end

    def string_parts(fields)
      parts = []
      fields.each do |field|
        next unless field.is_a?(Hash)

        str_node = field["String"]
        sval = str_node.is_a?(Hash) ? str_node["sval"] : nil
        parts << sval unless sval.nil?
      end
      parts
    end

    def extract_column_ref(cref_hash, column_refs)
      return unless cref_hash.is_a?(Hash) && cref_hash["fields"].is_a?(Array)

      parts = string_parts(cref_hash["fields"])
      return if parts.empty?

      if parts.length == 1
        column_refs << SQLQL::Core::Parser::ColumnRef.new(column: parts[0])
      else
        column_refs << SQLQL::Core::Parser::ColumnRef.new(table: parts[parts.length - 2], column: parts[parts.length - 1])
      end
    end

    def extract_select_targets(target_list)
      targets = []
      return targets unless target_list.is_a?(Array)

      target_list.each do |entry|
        rt = entry.is_a?(Hash) ? entry["ResTarget"] : nil
        next unless rt.is_a?(Hash)

        alias_name = rt["name"]
        alias_name = nil if alias_name.is_a?(String) && alias_name.empty?
        val = rt["val"]
        next unless val.is_a?(Hash)

        if val.key?("ColumnRef")
          target = parse_column_target(val["ColumnRef"], alias_name)
          targets << target unless target.nil?
        elsif val.key?("FuncCall")
          targets << SQLQL::Core::Parser::SelectTarget.new(
            kind: :func, func_name: extract_func_name(val["FuncCall"]), alias_name: alias_name
          )
        elsif val.key?("A_Const")
          targets << SQLQL::Core::Parser::SelectTarget.new(
            kind: :literal, literal_type: extract_const_type(val["A_Const"]), alias_name: alias_name
          )
        else
          targets << SQLQL::Core::Parser::SelectTarget.new(kind: :unknown, alias_name: alias_name)
        end
      end
      targets
    end

    def parse_column_target(cref, alias_name)
      fields = cref.is_a?(Hash) ? cref["fields"] : nil
      return nil unless fields.is_a?(Array)

      has_star = false
      fields.each { |f| has_star = true if f.is_a?(Hash) && f.key?("A_Star") }
      parts = string_parts(fields)

      if has_star
        if parts.empty?
          SQLQL::Core::Parser::SelectTarget.new(kind: :star)
        else
          SQLQL::Core::Parser::SelectTarget.new(kind: :table_star, table: parts[parts.length - 1])
        end
      elsif parts.length == 1
        SQLQL::Core::Parser::SelectTarget.new(kind: :column, column: parts[0], alias_name: alias_name)
      elsif parts.length >= 2
        SQLQL::Core::Parser::SelectTarget.new(
          kind: :column, table: parts[parts.length - 2], column: parts[parts.length - 1], alias_name: alias_name
        )
      end
    end

    def extract_func_name(func_call)
      return nil unless func_call.is_a?(Hash) && func_call["funcname"].is_a?(Array)

      names = string_parts(func_call["funcname"])
      names.empty? ? nil : names[names.length - 1]
    end

    def extract_const_type(aconst)
      return "unknown" unless aconst.is_a?(Hash)

      if aconst.key?("ival")
        "bigint"
      elsif aconst.key?("fval")
        "numeric"
      elsif aconst.key?("sval")
        "text"
      elsif aconst.key?("boolval")
        "boolean"
      else
        "unknown"
      end
    end
  end
end
