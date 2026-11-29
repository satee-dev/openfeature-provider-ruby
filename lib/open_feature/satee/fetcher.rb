# frozen_string_literal: true

require "net/http"
require "timeout"
require_relative "flag_file"
require_relative "version"

module OpenFeature
  module Satee
    # Downloads the flag file, one connection per request so nothing outlives it, a fork included.
    class Fetcher
      MAX_BODY_BYTES = 4 * 1024 * 1024
      USER_AGENT = "satee-openfeature-ruby/#{VERSION}"

      class RequestTimeout < Timeout::Error; end

      # body is nil unless the server sent a file the held ETag does not already name.
      Response = Data.define(:status, :etag, :body) do
        def unchanged? = status == 304 || (status == 200 && body.nil?)
      end

      def initialize(base_url:, path:)
        @url = "#{base_url.to_s.sub(%r{/+\z}, "")}#{path}"
      end

      def inspect = "#<#{self.class.name}>"

      def get(etag:, timeout:)
        raise ArgumentError, "timeout must be a positive number of seconds" unless timeout.is_a?(Numeric) && timeout.positive? && timeout.to_f.finite?

        Timeout.timeout(timeout, RequestTimeout) { request(URI(@url), etag, timeout) }
      end

      private

      def request(uri, held_etag, timeout)
        get = Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT)
        get["If-None-Match"] = held_etag if held_etag
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = http.read_timeout = http.write_timeout = http.ssl_timeout = timeout
        http.max_retries = 0
        http.start do
          http.request(get) do |response|
            etag = response["ETag"]
            status = response.code.to_i
            body = read_body(response) if status == 200 && !(etag && etag == held_etag)
            # Returning from inside the block drops an unread body with the connection; after the block, Net::HTTP
            # would read all of it, with no size cap.
            return Response.new(status:, etag:, body:)
          end
        end
      end

      def read_body(response)
        raise FlagFileError, "file is larger than 4 MiB" if response["Content-Length"].to_i > MAX_BODY_BYTES

        body = +"".b
        response.read_body do |chunk|
          body << chunk
          raise FlagFileError, "file is larger than 4 MiB" if body.bytesize > MAX_BODY_BYTES
        end
        body
      end
    end
  end
end
