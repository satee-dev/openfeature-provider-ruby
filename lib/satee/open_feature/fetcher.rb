# frozen_string_literal: true

require "net/http"
require "timeout"

module Satee
  module OpenFeature
    # @api private
    # Downloads the flag file, one connection per request so nothing outlives it, a fork included.
    class Fetcher
      MAX_BODY_BYTES = 4 * 1024 * 1024
      USER_AGENT = "satee-openfeature-ruby/#{VERSION}"
      # The name the timeout gem gives its watcher thread, which is not part of its API.
      TIMEOUT_THREAD = "Timeout stdlib thread"

      class RequestTimeout < Timeout::Error; end

      # The flag file the held ETag already names: a 304, or a 200 that carries that ETag.
      NotModified = Data.define

      # body is nil for any status but 200.
      Response = Data.define(:status, :etag, :body)

      def initialize(base_url:, path:)
        @url = "#{base_url.sub(%r{/+\z}, "")}#{path}"
      end

      def inspect = "#<#{self.class.name}>"

      def get(etag:, timeout:)
        Timeout.timeout(timeout, RequestTimeout, "request timed out") do
          self.class.mark_timeout_thread_fork_safe
          request(URI(@url), etag, timeout)
        end
      rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout
        raise RequestTimeout, "request timed out"
      end

      # Forking servers that preload the app, such as Puma, warn about each thread alive at boot that is not marked
      # fork safe. The request starts Timeout's watcher, and Timeout starts a new one whenever it finds it dead, as
      # in a forked child.
      def self.mark_timeout_thread_fork_safe
        return if @marked_watcher&.alive?

        watcher = Thread.list.find { it.name == TIMEOUT_THREAD }
        watcher&.thread_variable_set(:fork_safe, true)
        @marked_watcher = watcher
      end

      private

      def request(uri, held_etag, timeout)
        get = Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT)
        get["If-None-Match"] = held_etag if held_etag
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: timeout, # steep:ignore ArgumentTypeMismatch
          read_timeout: timeout, write_timeout: timeout, ssl_timeout: timeout, max_retries: 0) do |http| # steep:ignore BlockBodyTypeMismatch
          http.request(get) do |response|
            etag = response["ETag"]
            status = response.code.to_i
            # Returning from inside the block drops an unread body with the connection; after the block, Net::HTTP
            # would read all of it, with no size cap.
            return NotModified.new if status == 304 || (status == 200 && etag && etag == held_etag)
            body = read_body(response) if status == 200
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
