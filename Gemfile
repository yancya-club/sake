# frozen_string_literal: true

source "https://rubygems.org"

# Shared Live Query reads landed after 0.2.0 (sqlql/sqlql#7).
gem "sqlql", git: "https://github.com/sqlql/sqlql.git", ref: "1caeb4712070ba95a78ab5d18e9ca295a7c9626b"
gem "pg", "~> 1.5"
gem "pg_query", "~> 6.0"
gem "puma", "~> 6.4"
gem "rack", "~> 3.0"

group :development, :test do
  gem "rake", "~> 13.0"
  gem "test-unit", "~> 3.6"
end
