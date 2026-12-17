# frozen_string_literal: true

# Emit each DSL definition as a Ruby expression for Spinel. The server never
# loads source files at runtime. Keep the same order as CommandLoader.
files = Dir.glob(File.expand_path("../db/commands/*.rb", __dir__)).sort
abort "No command definitions found" if files.empty?

puts <<~RUBY
  # frozen_string_literal: true
  module SakeCellar
    module CommandLoader
      def self.load_commands(commands_dir:)
        commands = []
RUBY
files.each do |path|
  puts "      commands << (begin"
  puts File.read(path)
  puts "      end).to_command_spec"
end
puts <<~RUBY
        SQLQL::Core::CommandRegistry.new(commands: commands)
      end
    end
  end
RUBY
