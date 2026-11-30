# frozen_string_literal: true

require "net/http"
require "timeout"

module Satee
  module OpenFeature
    class Provider
      # Requests the flag file, each request on its own thread and its own connection. A request ends on its own
      # within its timeout, so a caller that stops waiting earlier can ignore the result.
      class Transport
        Response = Data.define(:status, :etag, :body, :retry_after)
        Failure = Data.define(:error_class)
        class TimedOut < StandardError; end

        def initialize(uri, user_agent:, timeout: 5)
          @uri = uri
          @user_agent = user_agent
          @timeout = timeout
        end

        # Yields a Response, or a Failure when no whole response arrived in time.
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
          rescue => e
            Failure.new(error_class: e.class)
          ensure
            close(connection)
          end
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
