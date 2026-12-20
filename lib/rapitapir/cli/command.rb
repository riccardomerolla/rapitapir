# frozen_string_literal: true

require 'optparse'
require 'fileutils'
require 'json'
require_relative 'endpoint_loader'
require_relative 'ai_coordinator'

module RapiTapir
  module CLI
    # Command-line interface for RapiTapir operations
    #
    # Owns argument parsing and dispatch only. Endpoint loading lives in
    # EndpointLoader and the `ai` subcommand tree in AICoordinator.
    class Command
      attr_reader :options

      def initialize(args = ARGV)
        @args = args
        @options = {
          input: nil,
          output: nil,
          format: 'json',
          config: {}
        }
        @endpoint_loader = EndpointLoader.new
      end

      def run
        parser = create_option_parser

        begin
          parser.parse!(@args)
          command = @args.shift
          dispatch_command(command, parser)
        rescue OptionParser::InvalidOption => e
          handle_option_error(e, parser)
        rescue StandardError => e
          handle_general_error(e)
        end
      end

      def dispatch_command(command, parser)
        case command
        when 'generate'
          run_generate(@args)
        when 'export'
          run_export(@args)
        when 'serve'
          run_serve(@args)
        when 'validate'
          run_validate
        when 'ai'
          AICoordinator.new(options: @options, loader: @endpoint_loader).run(@args)
        when 'version'
          puts "RapiTapir version #{RapiTapir::VERSION}"
        when 'help', nil
          puts parser.help
        else
          handle_unknown_command(command, parser)
        end
      end

      def handle_unknown_command(command, parser)
        puts "Unknown command: #{command}"
        puts parser.help
        exit 1
      end

      def handle_option_error(error, parser)
        puts "Error: #{error.message}"
        puts parser.help
        exit 1
      end

      def handle_general_error(error)
        puts "Error: #{error.message}"
        raise error if ENV['RSPEC_RUNNING']

        exit 1
      end

      private

      def create_option_parser
        OptionParser.new do |opts|
          setup_banner_and_commands(opts)
          setup_file_options(opts)
          setup_config_options(opts)
          setup_help_and_version_options(opts)
        end
      end

      def setup_banner_and_commands(opts)
        opts.banner = 'Usage: rapitapir [options] command [args]'
        opts.separator ''
        opts.separator 'Commands:'
        opts.separator '  generate TYPE    Generate clients or documentation'
        opts.separator '  serve           Start documentation server'
        opts.separator '  validate        Validate endpoint definitions'
        opts.separator '  version         Show version'
        opts.separator '  help            Show this help'
        opts.separator ''
        opts.separator 'Options:'
      end

      def setup_file_options(opts)
        opts.on('-i', '--input FILE', '--endpoints FILE', 'Input Ruby file with endpoint definitions') do |file|
          @options[:input] = file
        end

        opts.on('-o', '--output FILE', 'Output file path') do |file|
          @options[:output] = file
        end

        opts.on('-f', '--format FORMAT', 'Output format (json, yaml, ts, py, md, html)') do |format|
          @options[:format] = format
        end
      end

      def setup_config_options(opts)
        setup_generic_config_option(opts)
        setup_specific_config_options(opts)
      end

      def setup_generic_config_option(opts)
        opts.on('-c', '--config KEY=VALUE', 'Configuration option (can be used multiple times)') do |config|
          key, value = config.split('=', 2)
          @options[:config][key.to_sym] = value
        end
      end

      def setup_specific_config_options(opts)
        config_mappings = {
          '--base-url URL' => [:base_url, 'Base URL for the API'],
          '--client-name NAME' => [:client_name, 'Name for generated client class'],
          '--package-name NAME' => [:package_name, 'Package name for generated client'],
          '--client-version VERSION' => [:version, 'Version for generated client']
        }

        config_mappings.each do |option_spec, (config_key, description)|
          opts.on(option_spec, description) do |value|
            @options[:config][config_key] = value
          end
        end
      end

      public

      def setup_help_and_version_options(opts)
        opts.on('-v', '--version', 'Show RapiTapir version') do
          puts "RapiTapir version #{RapiTapir::VERSION}"
          exit
        end

        opts.on('-h', '--help', 'Show this help') do
          puts opts
          exit
        end
      end

      private

      def require_input!
        return if @options[:input]

        puts 'Error: --endpoints is required'
        exit 1
      end

      def require_input_and_output!
        require_input!
        return if @options[:output]

        puts 'Error: --output is required'
        exit 1
      end

      def run_generate(args)
        type = args.shift
        unless type
          puts 'Error: Generate command requires a type'
          puts 'Available types: openapi, client, docs, mcp'
          exit 1
        end

        case type
        when 'openapi'
          generate_openapi
        when 'client'
          client_type = args.shift || 'typescript'
          generate_client(client_type)
        when 'docs'
          docs_type = args.shift || 'html'
          generate_docs(docs_type)
        when 'scaffold'
          generate_scaffold(args)
        when 'mcp'
          generate_mcp
        else
          puts "Error: Unknown generation type: #{type}"
          # Keep this list stable for backward compatibility with existing tests
          puts 'Available types: openapi, client, docs, mcp'
          exit 1
        end
      end

      def run_serve(args)
        port = args.shift || '3000'

        unless @options[:input]
          puts 'Error: --endpoints option is required for serve command'
          exit 1
        end

        require_relative 'server'
        server = CLI::Server.new(endpoints_file: @options[:input], port: port.to_i, config: @options[:config] || {})
        puts "Starting documentation server on port #{port}..."
        server.start
      end

      def run_validate
        require_input!

        endpoints = @endpoint_loader.load(@options[:input])
        require_relative 'validator'
        validator = CLI::Validator.new(endpoints)

        if validator.validate
          puts '✓ All endpoints are valid'
        else
          puts '✗ Validation failed:'
          validator.errors.each { |error| puts "  - #{error}" }
          exit 1
        end
      end

      def run_export(args)
        type = args.shift
        unless type
          puts 'Error: Export command requires a type'
          puts 'Available types: mcp'
          exit 1
        end

        case type
        when 'mcp'
          generate_mcp
        else
          puts "Error: Unknown export type: #{type}"
          puts 'Available types: mcp'
          exit 1
        end
      end

      def generate_openapi
        require_input_and_output!

        begin
          endpoints = @endpoint_loader.load(@options[:input])
          generator = create_openapi_generator(endpoints)
          content = generate_openapi_content(generator)
          save_openapi_output(content)
        rescue StandardError => e
          handle_openapi_error(e)
        end
      end

      def create_openapi_generator(endpoints)
        require_relative '../openapi/schema_generator'

        openapi_info = build_openapi_info
        openapi_servers = build_openapi_servers

        RapiTapir::OpenAPI::SchemaGenerator.new(
          endpoints: endpoints,
          info: openapi_info,
          servers: openapi_servers
        )
      end

      def build_openapi_info
        {
          title: @options[:config][:title] || 'API Documentation',
          version: @options[:config][:version] || '1.0.0',
          description: @options[:config][:description] || 'Auto-generated API documentation'
        }
      end

      def build_openapi_servers
        servers = []
        servers << { url: @options[:config][:base_url] } if @options[:config][:base_url]
        servers
      end

      def generate_openapi_content(generator)
        case @options[:format]
        when 'yaml', 'yml'
          generator.to_yaml
        else
          generator.to_json
        end
      end

      def save_openapi_output(content)
        if @options[:output]
          File.write(@options[:output], content)
          puts "OpenAPI schema saved to #{@options[:output]}"
        else
          puts content
        end
      end

      def handle_openapi_error(error)
        puts "Error generating OpenAPI schema: #{error.message}"
        puts "Backtrace: #{error.backtrace.first(5).join("\n")}"
        exit 1
      end

      def generate_client(client_type)
        require_input_and_output!

        endpoints = @endpoint_loader.load(@options[:input])
        generator, extension = create_client_generator(client_type, endpoints)
        content = generator.generate
        save_client_output(content, client_type, extension)
      end

      def create_client_generator(client_type, endpoints)
        case client_type
        when 'typescript', 'ts'
          generator = create_typescript_generator(endpoints)
          [generator, 'ts']
        when 'python', 'py'
          handle_python_generator_not_implemented
        else
          handle_unknown_client_type(client_type)
        end
      end

      def create_typescript_generator(endpoints)
        require_relative '../client/typescript_generator'
        RapiTapir::Client::TypescriptGenerator.new(
          endpoints: endpoints,
          config: @options[:config]
        )
      end

      def handle_python_generator_not_implemented
        puts 'Error: Python client generator not implemented yet'
        exit 1
      end

      def handle_unknown_client_type(client_type)
        puts "Error: Unknown client type: #{client_type}"
        puts 'Available types: typescript, python'
        exit 1
      end

      def save_client_output(content, client_type, extension)
        if @options[:output]
          File.write(@options[:output], content)
          puts "#{client_type.capitalize} client saved to #{@options[:output]}"
        else
          default_output = "api-client.#{extension}"
          File.write(default_output, content)
          puts "#{client_type.capitalize} client saved to #{default_output}"
        end
      end

      def generate_docs(docs_type)
        require_input_and_output!

        endpoints = @endpoint_loader.load(@options[:input])
        generator, extension = create_docs_generator(docs_type, endpoints)
        content = generator.generate
        save_docs_output(content, docs_type, extension)
      end

      def create_docs_generator(docs_type, endpoints)
        case docs_type
        when 'markdown', 'md'
          generator = create_markdown_generator(endpoints)
          [generator, 'md']
        when 'html'
          generator = create_html_generator(endpoints)
          [generator, 'html']
        else
          handle_unknown_docs_type(docs_type)
        end
      end

      def generate_scaffold(_args)
        unless @options[:input]
          puts 'Error: --input must point to an OpenAPI/Swagger JSON file'
          exit 1
        end

        output_dir = @options[:output] || 'rapitapir_sinatra_app'

        begin
          require_relative 'scaffold_generator'
          generator = RapiTapir::CLI::ScaffoldGenerator.new(
            openapi_path: @options[:input],
            output_dir: output_dir,
            config: @options[:config]
          )
          generator.generate!
          puts "Scaffold generated at #{output_dir}"
          puts "Next steps:\n  1) cd #{output_dir}\n  2) bundle install\n  3) bundle exec rake db:create db:migrate\n  4) bundle exec rackup"
        rescue StandardError => e
          puts "Error generating scaffold: #{e.message}"
          puts e.backtrace.first(5).join("\n")
          exit 1
        end
      end

      def create_markdown_generator(endpoints)
        require_relative '../docs/markdown_generator'
        RapiTapir::Docs::MarkdownGenerator.new(
          endpoints: endpoints,
          config: @options[:config]
        )
      end

      def create_html_generator(endpoints)
        require_relative '../docs/html_generator'
        RapiTapir::Docs::HtmlGenerator.new(
          endpoints: endpoints,
          config: @options[:config]
        )
      end

      def handle_unknown_docs_type(docs_type)
        puts "Error: Unknown documentation type: #{docs_type}"
        puts 'Available types: markdown, html'
        exit 1
      end

      def save_docs_output(content, docs_type, extension)
        if @options[:output]
          File.write(@options[:output], content)
          puts "#{docs_type.capitalize} documentation saved to #{@options[:output]}"
        else
          default_output = "api-docs.#{extension}"
          File.write(default_output, content)
          puts "#{docs_type.capitalize} documentation saved to #{default_output}"
        end
      end

      def generate_mcp
        require_input!

        endpoints = @endpoint_loader.load(@options[:input])
        require_relative '../ai/mcp'
        exporter = RapiTapir::AI::MCP::Exporter.new(endpoints)
        content = JSON.pretty_generate(exporter.as_mcp_context)
        save_mcp_output(content)
      end

      def save_mcp_output(content)
        output_file = @options[:output] || 'mcp-context.json'
        File.write(output_file, content)
        puts "MCP context exported to #{output_file}"
      end
    end
  end
end
