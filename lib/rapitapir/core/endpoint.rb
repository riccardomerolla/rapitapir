# frozen_string_literal: true

require_relative '../types'

module RapiTapir
  module Core
    # Error raised when an endpoint's request or configuration is invalid
    class ValidationError < StandardError; end

    # Core endpoint definition representing an HTTP API endpoint
    #
    # Encapsulates the definition of an HTTP endpoint including its method, path,
    # input parameters, output formats, error responses, security schemes,
    # custom validators, and metadata.
    #
    # @example Create an endpoint
    #   endpoint = RapiTapir::Core::Endpoint.get('/users/{id}')
    #     .in(path_param(:id, :integer))
    #     .out(json_output(user_schema))
    class Endpoint
      HTTP_METHODS = %i[get post put patch delete options head].freeze

      attr_reader :method, :path, :inputs, :outputs, :errors, :metadata,
                  :security_schemes, :custom_validators

      def initialize(**options)
        @method = options[:method]
        @path = options[:path]
        @inputs = (options[:inputs] || []).freeze
        @outputs = (options[:outputs] || []).freeze
        @errors = (options[:errors] || []).freeze
        @metadata = (options[:metadata] || {}).freeze
        @security_schemes = (options[:security_schemes] || []).freeze
        @custom_validators = (options[:custom_validators] || []).freeze
      end

      HTTP_METHODS.each do |http_method|
        define_singleton_method(http_method) do |path = nil|
          new(method: http_method, path: path)
        end
      end

      def in(input)
        validate_input!(input)
        copy_with(inputs: inputs + [input])
      end

      def out(output)
        validate_output!(output)
        copy_with(outputs: outputs + [output])
      end

      def error_out(code, output, **options)
        validate_status_code!(code)
        validate_output!(output)
        error_entry = { code: code, output: output }.merge(options)
        copy_with(errors: errors + [error_entry])
      end

      def with_metadata(**meta)
        copy_with(metadata: metadata.merge(meta))
      end

      def description(text)
        with_metadata(description: text)
      end

      def summary(text)
        with_metadata(summary: text)
      end

      def tag(name)
        with_metadata(tag: name)
      end

      def deprecated(*args, **kwargs)
        # Support both deprecated(true/false) and deprecated(flag: true/false)
        flag_value = if args.length.positive?
                       args.first
                     else
                       kwargs.fetch(:flag, true)
                     end
        with_metadata(deprecated: flag_value)
      end

      # Mark this endpoint for MCP export
      def mcp_export
        with_metadata(mcp_export: true)
      end

      # Returns true if this endpoint is marked for MCP export
      def mcp_export?
        metadata[:mcp_export] == true
      end

      # Configure RAG inference for this endpoint
      def rag_inference(llm:, retrieval:, context_fields: [], config: {})
        rag_config = {
          llm: llm,
          retrieval: retrieval,
          context_fields: context_fields,
          config: config
        }
        with_metadata(rag_inference: rag_config)
      end

      # Returns true if this endpoint has RAG inference configured
      def rag_inference?
        metadata.key?(:rag_inference)
      end

      # Get RAG configuration for this endpoint
      def rag_config
        metadata[:rag_inference]
      end

      # Configure LLM instruction generation for this endpoint
      def llm_instruction(purpose:, fields: :all, **options)
        llm_config = {
          purpose: purpose,
          fields: fields,
          options: options
        }

        with_metadata(llm_instruction: llm_config)
      end

      # Check if this endpoint has LLM instruction generation configured
      def llm_instruction?
        metadata.key?(:llm_instruction)
      end

      # Get LLM instruction configuration for this endpoint
      def llm_instruction_config
        metadata[:llm_instruction]
      end

      # Attach an authentication scheme to this endpoint
      def security_in(auth_scheme)
        copy_with(
          inputs: inputs + [auth_scheme],
          security_schemes: security_schemes + [auth_scheme]
        )
      end

      # Attach a custom validator proc run against extracted inputs
      def validate_request_with(validator)
        copy_with(custom_validators: custom_validators + [validator])
      end

      # Type validation helper: validates a value against a type definition
      def validate_with_type(type, value)
        return true if type.nil?

        type.validate(value)
        true
      rescue Types::CoercionError => e
        raise ValidationError, "Type validation failed: #{e.message}"
      end

      # Process extracted request inputs through custom validators and type validation
      def process_request(extracted_inputs)
        run_custom_validators(extracted_inputs)
        validate_input_values(extracted_inputs)
        extracted_inputs
      end

      # Validate input/output types for a given input/output hash
      # Raises validation errors if invalid, returns true if valid
      def validate!(input_hash = {}, output_hash = {}) # rubocop:disable Naming/PredicateMethod
        validate_inputs!(input_hash)
        validate_outputs!(output_hash) unless output_hash.empty?
        validate_security_schemes!
        validate_type_consistency!
        true
      end

      # Generate an OpenAPI 3.0 operation spec for this endpoint
      def to_openapi_spec
        spec = build_base_spec
        add_parameters_to_spec(spec)
        add_request_body_to_spec(spec)
        add_responses_to_spec(spec)
        add_error_responses_to_spec(spec)
        add_security_to_spec(spec)
        spec.compact
      end

      def to_h
        {
          method: method,
          path: path,
          inputs: inputs.map(&:to_h),
          outputs: outputs.map(&:to_h),
          errors: errors,
          metadata: metadata
        }
      end

      private

      def copy_with(**changes)
        self.class.new(
          method: changes.fetch(:method, method),
          path: changes.fetch(:path, path),
          inputs: changes.fetch(:inputs, inputs),
          outputs: changes.fetch(:outputs, outputs),
          errors: changes.fetch(:errors, errors),
          metadata: changes.fetch(:metadata, metadata),
          security_schemes: changes.fetch(:security_schemes, security_schemes),
          custom_validators: changes.fetch(:custom_validators, custom_validators)
        )
      end

      def validate_input!(input)
        return if input.respond_to?(:kind) && input.respond_to?(:name) && input.respond_to?(:type)

        raise ArgumentError, 'Input must respond to :kind, :name, and :type'
      end

      def validate_output!(output)
        return if output.respond_to?(:kind) && output.respond_to?(:type)

        raise ArgumentError, 'Output must respond to :kind and :type'
      end

      def validate_status_code!(code)
        return if code.is_a?(Integer) && code >= 100 && code <= 599

        raise ArgumentError, "Invalid status code: #{code}. Must be an integer between 100-599"
      end

      def validate_inputs!(input_hash)
        inputs.each do |input|
          next unless input_hash.key?(input.name)

          unless input.valid_type?(input_hash[input.name])
            raise TypeError,
                  "Invalid type for input '#{input.name}': expected #{input.type}, got #{input_hash[input.name].class}"
          end
        end
      end

      def validate_outputs!(output_hash)
        outputs.each do |output|
          if output.type.is_a?(Hash)
            raise TypeError, "Invalid output hash: expected #{output.type}, got #{output_hash}" unless output.valid_type?(output_hash)
          else
            output_hash.each do |k, v|
              raise TypeError, "Invalid type for output '#{k}': expected #{output.type}, got #{v.class}" unless output.valid_type?(v)
            end
          end
        end
      end

      def validate_security_schemes!
        security_schemes.each do |scheme|
          next unless scheme.respond_to?(:options)

          raise ArgumentError, "Unknown authentication type: #{scheme.options[:auth_type]}" unless %i[bearer api_key basic].include?(scheme.options[:auth_type])
        end
      end

      def validate_type_consistency!
        inputs.each do |input|
          next if input.respond_to?(:validate)

          raise ArgumentError, "Input '#{input.name}' type does not support validation"
        end

        outputs.each do |output|
          next if output.kind == :status
          next if output.respond_to?(:validate)

          raise ArgumentError, 'Output type does not support validation'
        end
      end

      def run_custom_validators(extracted_inputs)
        custom_validators.each do |validator|
          validator.call(extracted_inputs)
        end
      end

      def validate_input_values(extracted_inputs)
        validation_errors = collect_input_validation_errors(extracted_inputs)
        raise ValidationError, build_validation_error_message(validation_errors) if validation_errors.any?
      end

      def collect_input_validation_errors(extracted_inputs)
        validation_errors = []

        inputs.each do |input|
          next unless extracted_inputs.key?(input.name)

          value = extracted_inputs[input.name]
          result = input.validate(value)
          next if result[:valid]

          add_input_errors_to_collection(validation_errors, input, result[:errors])
        end

        validation_errors
      end

      def add_input_errors_to_collection(validation_errors, input, errors)
        errors.each do |error|
          validation_errors << "Input '#{input.name}': #{error}"
        end
      end

      def build_validation_error_message(validation_errors)
        "Request validation failed:\n#{validation_errors.join("\n")}"
      end

      def build_base_spec
        {
          summary: metadata[:summary],
          description: metadata[:description],
          tags: Array(metadata[:tags]),
          parameters: [],
          responses: {}
        }
      end

      def add_parameters_to_spec(spec)
        inputs.each do |input|
          next if input.kind == :body

          spec[:parameters] << input.to_openapi_parameter
        end
      end

      def add_request_body_to_spec(spec)
        body_input = inputs.find { |i| i.kind == :body }
        return unless body_input

        spec[:requestBody] = {
          required: body_input.required?,
          content: {
            'application/json' => {
              schema: body_input.type.to_json_schema
            }
          }
        }
      end

      def add_responses_to_spec(spec)
        outputs.each do |output|
          next if output.kind == :status

          status_code = find_status_code || 200
          spec[:responses][status_code.to_s] = output.to_openapi_response
        end
      end

      def add_error_responses_to_spec(spec)
        errors.each do |error|
          spec[:responses][error[:code].to_s] = error[:output].to_openapi_response
        end
      end

      def add_security_to_spec(spec)
        return unless security_schemes.any?

        spec[:security] = security_schemes.map do |scheme|
          map_security_scheme_to_openapi(scheme)
        end
      end

      def map_security_scheme_to_openapi(scheme)
        case scheme.options[:auth_type]
        when :bearer
          { 'bearerAuth' => [] }
        when :api_key
          { 'apiKeyAuth' => [] }
        when :basic
          { 'basicAuth' => [] }
        else
          {}
        end
      end

      def find_status_code
        status_output = outputs.find { |o| o.kind == :status }
        status_output&.type
      end
    end
  end
end
