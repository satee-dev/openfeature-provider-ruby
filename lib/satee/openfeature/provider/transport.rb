# frozen_string_literal: true

require "net/http"
require "openssl"
require "timeout"
require "zlib"

module Satee
  module OpenFeature
    class Provider
      # Requests the flag file, each request on its own thread and its own connection. A request ends on its own
      # within its timeout, so a caller that stops waiting earlier can ignore the result.
      class Transport
        Response = Data.define(:status, :etag, :body, :retry_after)
        Failure = Data.define(:error_class)
        class TimedOut < StandardError; end

        # What a server, a network or a proxy can cause. Anything else raised while fetching is a defect in this
        # provider or the standard library.
        NETWORK_ERRORS = [
          TimedOut, Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError,
          Net::ProtocolError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Zlib::Error
        ].freeze

        def initialize(uri, user_agent:, timeout: 5)
          @uri = uri
          @user_agent = user_agent
          @timeout = timeout
        end

        # Yields a Response, a Failure when no whole response arrived in time, or a Defect.
        def get(etag:, &on_finish)
          headers = {"User-Agent" => @user_agent}
          headers["If-None-Match"] = etag if etag
          Thread.new { on_finish.call(fetch(headers)) }
        end

        private

        # Socket timeouts bound each connect, read and write rather than the request, so one deadline around the whole
        # exchange is what ends a slow proxy, handshake or trickling server.
        def fetch(headers)
          connection = Net::HTTP.new(@uri.hostname.to_s, @uri.port)
          connection.use_ssl = @uri.scheme == "https"
          connection.max_retries = 0
          connection.ignore_eof = false
          begin
            response = Timeout.timeout(@timeout, TimedOut) do
              connection.start
              connection.request(Net::HTTP::Get.new(@uri.request_uri, headers))
            end
            Response.new(status: response.code.to_i, etag: response["ETag"], body: response.body.to_s, retry_after: response["Retry-After"])
          rescue *NETWORK_ERRORS => e
            Failure.new(error_class: e.class)
          rescue => e
            Defect.from(e, hiding: url_parts)
          ensure
            close(connection)
          end
        end

        # The URL and its path, which holds the path ID, as a defect's message must never show them.
        def url_parts
          path = @uri.path.to_s
          {@uri.to_s => "[flag file URL]"}.merge((path.length > 1) ? {path => "[flag file path]"} : {})
        end

        # The deadline can land after the socket opens but before Net::HTTP marks the connection started, where
        # #finish would leave it open; #do_finish closes whatever socket exists.
        def close(connection)
          connection.send(:do_finish)
        rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
          nil
        end
      end
    end
  end
end
