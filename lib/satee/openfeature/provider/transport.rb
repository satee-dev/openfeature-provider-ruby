# frozen_string_literal: true

require "net/http"
require "openssl"
require "zlib"

module Satee
  module OpenFeature
    class Provider
      # Requests the flag file, each request on its own thread and its own connection. The timeout bounds each
      # connect, read and write, and reading the body stops once it has passed since the request started, but a server
      # can still hold a request past it, so a caller that stops waiting can ignore a late result.
      class Transport
        Response = Data.define(:status, :etag, :body, :retry_after)
        Failure = Data.define(:error_class)
        # A 200 whose ETag names the file the caller asked not to receive again. Its body was not read.
        Unread = Data.define

        # The decoded body counts against it too, so a small compressed body cannot expand past it.
        MAX_BODY_BYTES = 10 * 1024 * 1024
        COMPRESSED = %w[gzip x-gzip deflate].freeze

        class BodyTooLarge < StandardError; end

        class BodyTooSlow < StandardError; end

        class Unwanted < StandardError; end
        private_constant :Unwanted

        # What a server, a network or a proxy can cause. Anything else raised while fetching is a defect in this
        # provider or the standard library.
        NETWORK_ERRORS = [
          Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError,
          Net::ProtocolError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Zlib::Error, BodyTooLarge, BodyTooSlow
        ].freeze

        def initialize(uri, user_agent:, timeout: 5)
          @uri = uri
          @user_agent = user_agent
          @timeout = timeout
        end

        # Yields a Response, an Unread for a 200 that carries unwanted_etag, a Failure when no whole response arrived
        # in time, or a Defect.
        def get(etag:, unwanted_etag: nil, &on_finish)
          headers = {"User-Agent" => @user_agent}
          headers["If-None-Match"] = etag if etag
          Thread.new { on_finish.call(fetch(headers, unwanted_etag)) }
        end

        private

        def fetch(headers, unwanted_etag)
          deadline = now + @timeout
          connection = Net::HTTP.new(@uri.hostname.to_s, @uri.port)
          connection.use_ssl = @uri.scheme == "https"
          connection.max_retries = 0
          connection.ignore_eof = false
          connection.open_timeout = @timeout
          connection.read_timeout = @timeout
          connection.write_timeout = @timeout
          begin
            connection.start
            body = ""
            response = connection.request(Net::HTTP::Get.new(@uri.request_uri, headers)) do |answer|
              # Net::HTTP reads whatever body the block leaves unread, so only raising out of it skips the download.
              raise Unwanted if unwanted_etag && answer.code == "200" && answer["ETag"] == unwanted_etag
              body = read_body(answer, deadline)
            end
            Response.new(status: response.code.to_i, etag: response["ETag"], body:, retry_after: response["Retry-After"])
          rescue Unwanted
            Unread.new
          rescue *NETWORK_ERRORS => e
            Failure.new(error_class: e.class)
          rescue => e
            Defect.from(e, hiding: url_parts)
          ensure
            close(connection)
          end
        end

        # Inflates the body itself rather than through Net::HTTP, so the deadline is checked on every chunk read
        # from the socket, including those a gzip header swallows without producing output.
        def read_body(response, deadline)
          raise BodyTooLarge if response.content_length.to_i > MAX_BODY_BYTES
          response.decode_content = false
          inflater = Zlib::Inflate.new(32 + Zlib::MAX_WBITS) if COMPRESSED.include?(response["Content-Encoding"]&.downcase)
          body = +""
          begin
            response.read_body do |chunk|
              raise BodyTooSlow if now > deadline
              if inflater
                inflater.inflate(chunk) { |piece| append_within_limit(body, piece) }
              else
                append_within_limit(body, chunk)
              end
            end
            append_within_limit(body, inflater.finish) if inflater&.total_in&.positive?
          ensure
            inflater&.close
          end
          body
        end

        def append_within_limit(body, piece)
          raise BodyTooLarge if body.bytesize + piece.bytesize > MAX_BODY_BYTES
          body << piece
          nil
        end

        def now
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end

        # The URL and its path, which holds the path ID, as a defect's message must never show them.
        def url_parts
          path = @uri.path.to_s
          {@uri.to_s => "[flag file URL]"}.merge((path.length > 1) ? {path => "[flag file path]"} : {})
        end

        def close(connection)
          connection.finish if connection.started?
        rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
          nil
        end
      end
    end
  end
end
