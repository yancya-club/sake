# frozen_string_literal: true

module SakeCellar
  # Evaluates db/commands/*.rb (SQLQL CommandDSL). It is apart from schema.rb:
  # `eval` of a file is Ruby at run time, which Spinel does not compile ahead
  # of time, while the schema itself is static.
  module CommandLoader
    def self.load_commands(commands_dir:)
      compiled = Dir.glob(File.join(commands_dir, "*.rb")).sort.filter_map do |path|
        res = eval(File.read(path), TOPLEVEL_BINDING, path) # rubocop:disable Security/Eval
        res.is_a?(SQLQL::Core::CommandDSL::CompiledCommand) ? res : nil
      end

      SQLQL::Core::CommandRegistry.new(
        commands: compiled.map(&:to_command_spec)
      )
    end
  end
end
