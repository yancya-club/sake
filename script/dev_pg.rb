# frozen_string_literal: true

# Boots a throwaway PostgreSQL cluster with the sake schema, commands and seeds.
# Usage: bundle exec ruby script/dev_pg.rb start DIR | stop DIR
# `start` prints the socket directory; connect with
#   postgres://sqlql_reader@/sake_test?host=DIR/s

require "fileutils"
require "open3"

ROOT = File.expand_path("..", __dir__)

def pg_bin(name)
  %w[18 17 16].map { |v| "/opt/homebrew/opt/postgresql@#{v}/bin/#{name}" }
    .push("/usr/lib/postgresql/18/bin/#{name}")
    .find { |p| File.executable?(p) } || name
end

def run!(*cmd)
  out, err, st = Open3.capture3(*cmd)
  raise "#{cmd.first} failed: #{err}#{out}" unless st.success?

  out
end

action, dir = ARGV
abort "usage: dev_pg.rb start|stop DIR" if dir.nil?
dir = File.expand_path(dir)
data = File.join(dir, "d")
sock = File.join(dir, "s")

case action
when "start"
  require "pg"
  require "sqlql"
  require "sqlql/adapters/pg/migrator"
  require "sqlql/adapters/pg/command_syncer"

  FileUtils.mkdir_p(sock)
  run!(pg_bin("initdb"), "-D", data, "-U", "sqlql_migrator", "--auth=trust", "--no-locale", "-E", "UTF8")
  opts = "-c listen_addresses='' -c unix_socket_directories='#{sock}' -c fsync=off"
  run!(pg_bin("pg_ctl"), "-D", data, "-l", File.join(dir, "pg.log"), "-w", "-o", opts, "start")

  PG.connect(host: sock, user: "sqlql_migrator", dbname: "postgres").exec("CREATE DATABASE sake_test")
  conn = PG.connect(host: sock, user: "sqlql_migrator", dbname: "sake_test")
  conn.exec(File.read(File.join(ROOT, "db/init/00_roles.sql")))
  SQLQL::Adapters::Pg::Migrator.new(connection: conn, migrations_dir: File.join(ROOT, "db/migrations")).migrate
  compiled = Dir.glob(File.join(ROOT, "db/commands/*.rb")).sort.filter_map do |path|
    res = eval(File.read(path), TOPLEVEL_BINDING, path) # rubocop:disable Security/Eval
    res.is_a?(SQLQL::Core::CommandDSL::CompiledCommand) ? res : nil
  end
  SQLQL::Adapters::Pg::CommandSyncer.new(connection: conn, owner: "sqlql_writer", app_role: "sqlql_app")
    .sync(compiled, prune: true)
  conn.exec(File.read(File.join(ROOT, "db/seeds.sql")))
  conn.close
  puts sock
when "stop"
  run!(pg_bin("pg_ctl"), "-D", data, "-m", "fast", "stop")
  FileUtils.rm_rf(dir)
else
  abort "unknown action: #{action}"
end
