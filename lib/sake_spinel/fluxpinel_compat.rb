# frozen_string_literal: true

# Fluxpinel (spinel c37cf0644): a method that the interpreter runs does not
# find a constant of a native module through its lexical scope. The adapters
# of SQLQL, which the interpreter runs, name `Core::Engine` inside
# `module SQLQL; module Adapters`, and `SQLQL::Core` is native. The alias puts
# the constant on `SQLQL::Adapters`, a module of the interpreter, where the
# lookup does find it. Remove the file when Fluxpinel resolves the constant.
module SQLQL
  module Adapters
  end
end
SQLQL::Adapters.const_set(:Core, SQLQL::Core) unless SQLQL::Adapters.const_defined?(:Core, false)
