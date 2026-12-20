# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe RapiTapir::CLI::EndpointLoader do
  let(:loader) { described_class.new }

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  def write_file(name, content)
    path = File.join(@dir, name)
    File.write(path, content)
    path
  end

  describe '#load' do
    it 'loads endpoints assigned to a variable' do
      path = write_file('endpoints.rb', <<~RUBY)
        require 'rapitapir'

        endpoints = [
          RapiTapir.get('/users')
            .ok(RapiTapir::Types.array(RapiTapir::Types.string))
            .build
        ]
      RUBY

      endpoints = loader.load(path)

      expect(endpoints).to be_an(Array)
      expect(endpoints.size).to eq(1)
      expect(endpoints.first).to be_a(RapiTapir::Core::Endpoint)
      expect(endpoints.first.path).to eq('/users')
    end

    it 'loads endpoints registered through the builder fallback' do
      path = write_file('api.rb', <<~RUBY)
        require 'rapitapir'

        RapiTapir.get('/health')
          .ok(RapiTapir::Types.string)
          .build
      RUBY

      endpoints = loader.load(path)

      expect(endpoints.size).to eq(1)
      expect(endpoints.first.path).to eq('/health')
    end

    it 'restores the global endpoint registry after loading' do
      before = RapiTapir.endpoints.size

      path = write_file('endpoints.rb', <<~RUBY)
        require 'rapitapir'

        endpoints = [RapiTapir.get('/x').build]
      RUBY

      loader.load(path)

      expect(RapiTapir.endpoints.size).to eq(before)
    end

    it 'raises for a missing file' do
      expect { loader.load('does_not_exist.rb') }
        .to raise_error(RuntimeError, /Input file not found/)
    end

    it 'raises for a file with a syntax error' do
      path = write_file('broken.rb', "RapiTapir.get('/x'\n")

      expect { loader.load(path) }
        .to raise_error(RuntimeError, /Syntax error/)
    end

    it 'raises when the file contains no endpoints' do
      path = write_file('empty.rb', "# nothing here\n")

      expect { loader.load(path) }
        .to raise_error(RuntimeError, /No endpoints found/)
    end
  end
end