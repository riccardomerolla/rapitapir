# frozen_string_literal: true

require_relative '../core/endpoint'

module RapiTapir
  module DSL
    # HTTP verbs mixin: concise uppercase verb methods for endpoint definitions.
    #
    # @example Usage
    #   include RapiTapir::DSL::HTTPVerbs
    #
    #   endpoint = GET('/users')
    #     .ok(RapiTapir::Types.array(UserSchema))
    #     .summary('Get all users')
    #     .build
    #
    # Verbs are generated from Core::Endpoint::HTTP_METHODS and delegate to
    # the corresponding RapiTapir module method, so the mixin never drifts
    # from the fluent DSL entry point.
    module HTTPVerbs
      Core::Endpoint::HTTP_METHODS.each do |http_method|
        define_method(http_method.to_s.upcase) do |path|
          RapiTapir.public_send(http_method, path)
        end
      end
    end
  end
end
