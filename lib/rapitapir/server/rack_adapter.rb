# frozen_string_literal: true

require 'rack'
require 'json'
require_relative '../core/endpoint'
require_relative 'path_matcher'

module RapiTapir
  module Server
    # Rack adapter for RapiTapir endpoints
    # Integrates RapiTapir with Rack-based applications and frameworks
    class RackAdapter
      attr_reader :endpoints, :middleware_stack, :error_handlers

      def initialize
        @endpoints = []
        @middleware_stack = []
        @error_handlers = {}
      end

      # Register an endpoint with a callable handler
      def register_endpoint(endpoint, handler)
        raise ArgumentError, 'Endpoint must be a RapiTapir::Core::Endpoint' unless endpoint.is_a?(RapiTapir::Core::Endpoint)
        raise ArgumentError, 'Handler must respond to call' unless handler.respond_to?(:call)

        register(endpoint, handler)
      end

      # Register an endpoint with a handler block
      def mount(endpoint, &handler)
        raise ArgumentError, 'Endpoint must be provided' unless endpoint
        raise ArgumentError, 'Handler block must be provided' unless block_given?

        register(endpoint, handler)
      end

      # Add middleware to the processing stack
      def use(middleware_class, *args, &block)
        @middleware_stack << [middleware_class, args, block]
      end

      # Register an error handler for a given error class
      def on_error(error_class, &handler)
        @error_handlers[error_class] = handler
      end

      # Main Rack application call method
      def call(env)
        app = build_app
        app.call(env)
      end

      # Build the complete middleware stack
      def build_app
        app = method(:handle_request)

        @middleware_stack.reverse.each do |middleware_class, args, block|
          app = middleware_class.new(app, *args, &block)
        end

        app
      end

      # Core request handler with full type validation
      def handle_request(env)
        request = Rack::Request.new(env)

        # Find matching endpoint
        endpoint_match = find_matching_endpoint(request)
        return not_found_response unless endpoint_match

        begin
          # Process the request through the endpoint with full validation
          process_request(request, endpoint_match)
        rescue Core::ValidationError => e
          validation_error_response(e)
        rescue Types::ValidationError => e
          type_validation_error_response(e)
        rescue Types::CoercionError => e
          coercion_error_response(e)
        rescue StandardError => e
          handle_custom_error(e) || error_response(e)
        end
      end

      private

      def register(endpoint, handler)
        endpoint.validate!
        path_matcher = PathMatcher.new(endpoint.path)

        @endpoints << {
          endpoint: endpoint,
          handler: handler,
          path_matcher: path_matcher
        }
      end

      def find_matching_endpoint(request)
        @endpoints.find do |endpoint_data|
          endpoint = endpoint_data[:endpoint]
          path_matcher = endpoint_data[:path_matcher]
          matches_method?(endpoint, request) && path_matcher.matches?(request.path_info)
        end
      end

      def matches_method?(endpoint, request)
        endpoint.method.to_s.upcase == request.request_method
      end

      def process_request(request, endpoint_match)
        endpoint = endpoint_match[:endpoint]
        handler = endpoint_match[:handler]
        path_matcher = endpoint_match[:path_matcher]

        # Extract path parameters
        path_params = path_matcher.match(request.path_info) || {}

        # Extract and validate inputs using the type system
        processed_inputs = extract_and_validate_inputs(request, endpoint, path_params)

        # Validate the complete request (custom validators + input validation)
        validated_inputs = endpoint.process_request(processed_inputs)

        # Call the handler with validated inputs
        result = handler.call(validated_inputs)

        # Validate and serialize response
        serialize_validated_response(result, endpoint)
      end

      def extract_and_validate_inputs(request, endpoint, path_params = {})
        inputs = {}

        endpoint.inputs.each do |input|
          processed_input = process_single_input(request, input, path_params)
          inputs.merge!(processed_input) if processed_input
        end

        inputs
      end

      def process_single_input(request, input, path_params)
        value = extract_input_value(request, input, path_params)

        # Handle required inputs
        validate_required_input(input, value)

        # Skip optional nil values
        return nil if value.nil? && input.optional?

        # Coerce and validate the value
        coerced_value = coerce_and_validate_input(input, value)
        { input.name => coerced_value }
      end

      def validate_required_input(input, value)
        return unless value.nil? && input.required?

        raise Core::ValidationError, "Required input '#{input.name}' is missing"
      end

      def coerce_and_validate_input(input, value)
        coerced_value = input.coerce(value)
        validation_result = input.validate(coerced_value)

        unless validation_result[:valid]
          errors = validation_result[:errors].join(', ')
          raise Core::ValidationError, "Input '#{input.name}' validation failed: #{errors}"
        end

        coerced_value
      rescue Types::CoercionError => e
        raise Core::ValidationError, "Input '#{input.name}' coercion failed: #{e.message}"
      end

      def extract_input_value(request, input, path_params)
        case input.kind
        when :query
          request.params[input.name.to_s]
        when :header
          extract_header_value(request, input)
        when :path
          path_params[input.name]
        when :body
          parse_request_body(request, input)
        end
      end

      def extract_header_value(request, input)
        header_name = case input.name
                      when :authorization
                        'HTTP_AUTHORIZATION'
                      else
                        "HTTP_#{input.name.to_s.upcase.gsub('-', '_')}"
                      end
        request.get_header(header_name)
      end

      def parse_request_body(request, input)
        body = request.body.read
        request.body.rewind

        return nil if body.empty?

        content_type = request.content_type&.downcase
        # Inputs may expose `format` directly; fall back to content-type detection
        format = (input.respond_to?(:format) && input.format) || detect_format_from_content_type(content_type)

        case format
        when :json
          JSON.parse(body)
        when :form
          Rack::Utils.parse_nested_query(body)
        else
          body
        end
      rescue JSON::ParserError => e
        raise Core::ValidationError, "Invalid JSON in request body: #{e.message}"
      end

      def detect_format_from_content_type(content_type)
        case content_type
        when %r{application/json}
          :json
        when %r{application/x-www-form-urlencoded}, %r{multipart/form-data}
          :form
        else
          :text
        end
      end

      def serialize_validated_response(result, endpoint)
        output, status_code = find_response_configuration(endpoint)

        if output
          build_validated_response(result, output, status_code)
        else
          build_default_response(result, status_code)
        end
      end

      def find_response_configuration(endpoint)
        output = find_response_output(endpoint)
        status_code = find_status_code(endpoint)

        [output, status_code]
      end

      def find_response_output(endpoint)
        endpoint.outputs.find { |o| o.kind == :json } ||
          endpoint.outputs.find { |o| o.kind == :text } ||
          endpoint.outputs.first
      end

      def find_status_code(endpoint)
        status_output = endpoint.outputs.find { |o| o.kind == :status }
        return status_output.type if status_output&.type

        declared = endpoint.outputs.find { |o| o.respond_to?(:status_code) && o.status_code }
        return declared.status_code if declared

        determine_default_status(endpoint.method)
      end

      def build_validated_response(result, output, status_code)
        validate_response_result(result, output)

        serialized = output.serialize(result)
        # Prefer the explicit content type declared on the output
        content_type = output.respond_to?(:content_type) && output.content_type ? output.content_type : determine_content_type(output)

        [status_code, { 'Content-Type' => content_type }, [serialized]]
      end

      def validate_response_result(result, output)
        return unless output.respond_to?(:validate)

        validation_result = output.validate(result)
        return if validation_result[:valid]

        errors = validation_result[:errors].join(', ')
        raise StandardError, "Response validation failed: #{errors}"
      end

      def build_default_response(result, status_code)
        # For 204 No Content, return an empty body and no content-type header
        return [204, {}, []] if status_code == 204

        [status_code, { 'Content-Type' => 'application/json' }, [JSON.generate(result)]]
      end

      def determine_content_type(output)
        # Fallback content-type resolution based on output kind
        return 'text/plain' if output.kind == :text

        'application/json'
      end

      def determine_default_status(method)
        case method
        when :post
          201
        when :delete
          204
        else
          200
        end
      end

      def handle_custom_error(error)
        handler = @error_handlers[error.class] || @error_handlers[StandardError]
        return nil unless handler

        begin
          result = handler.call(error)
          [500, { 'Content-Type' => 'application/json' }, [JSON.generate(result)]]
        rescue StandardError
          # If custom error handler fails, fall back to default
          nil
        end
      end

      # Error response helpers
      def not_found_response
        error_data = {
          error: 'Not Found',
          message: 'The requested endpoint was not found',
          code: 404
        }
        [404, { 'Content-Type' => 'application/json' }, [JSON.generate(error_data)]]
      end

      def validation_error_response(error)
        error_data = {
          error: 'Validation Error',
          message: error.message,
          code: 400
        }
        [400, { 'Content-Type' => 'application/json' }, [JSON.generate(error_data)]]
      end

      def type_validation_error_response(error)
        error_data = {
          error: 'Type Validation Error',
          message: error.message,
          type: error.type.to_s,
          value: error.value,
          errors: error.errors,
          code: 400
        }
        [400, { 'Content-Type' => 'application/json' }, [JSON.generate(error_data)]]
      end

      def coercion_error_response(error)
        error_data = {
          error: 'Type Coercion Error',
          message: error.message,
          type: error.type.to_s,
          value: error.value,
          reason: error.reason,
          code: 400
        }
        [400, { 'Content-Type' => 'application/json' }, [JSON.generate(error_data)]]
      end

      def error_response(error)
        error_data = {
          error: error.class.name,
          message: error.message,
          code: 500
        }

        [500, { 'Content-Type' => 'application/json' }, [JSON.generate(error_data)]]
      end
    end
  end
end
