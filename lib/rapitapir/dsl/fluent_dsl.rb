# frozen_string_literal: true

require_relative '../core/endpoint'
require_relative 'fluent_endpoint_builder'

# RapiTapir Ruby library for building type-safe HTTP APIs
# Provides a declarative way to define REST APIs with automatic validation
module RapiTapir
  # Fluent DSL entry point: RapiTapir.get('/users') and friends.
  #
  # One method per HTTP verb, each returning a DSL::FluentEndpointBuilder
  # for chainable endpoint definition. The verb list is shared with
  # Core::Endpoint::HTTP_METHODS so entry points can't drift apart.
  #
  # @example
  #   RapiTapir.get('/users/{id}')
  #     .path_param(:id, RapiTapir::Types.integer)
  #     .ok(RapiTapir::Types.hash({ 'id' => RapiTapir::Types.integer }))
  #     .build
  Core::Endpoint::HTTP_METHODS.each do |http_method|
    define_singleton_method(http_method) do |path|
      DSL::FluentEndpointBuilder.new(http_method, path)
    end
  end
end
