# frozen_string_literal: true

require "socket"
require "uri"

# A local HTTP/1.1 server on a real socket. Each request waits for the next queued answer.
class HttpServer
  Request = Data.define(:connection, :method, :path, :headers)

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @requests = Thread::Queue.new
    @answers = Thread::Queue.new
    @connections = 0
    @threads = []
    @acceptor = Thread.new do
      loop do
        socket = @server.accept
        @connections += 1
        connection = @connections
        @threads << Thread.new { serve(socket, connection) }
      end
    rescue IOError
      nil
    end
  end

  def uri(path = "/v1/0123456789abcdef0123456789abcdef/flags.json")
    URI("http://127.0.0.1:#{@server.addr[1]}#{path}")
  end

  def answer(status, headers = {}, body = "")
    @answers << [status, headers, body]
  end

  def hang
    @answers << :hang
  end

  def cut_off
    @answers << :cut_off
  end

  def trickle_headers
    @answers << :trickle_headers
  end

  def answer_without_http
    @answers << :not_http
  end

  def trickle_body
    @answers << :trickle_body
  end

  def next_request(timeout: 5)
    @requests.pop(timeout:)
  end

  def close
    @server.close
    @acceptor.join
    @threads.each(&:kill)
  end

  private

  def serve(socket, connection)
    while (line = socket.gets)
      method, path = line.split
      headers = {}
      while (header = socket.gets) && header != "\r\n"
        name, value = header.split(":", 2)
        headers[name.downcase] = value.strip
      end
      @requests << Request.new(connection:, method:, path:, headers:)
      respond(socket, @answers.pop)
    end
  rescue IOError, SystemCallError
    nil
  ensure
    socket.close
  end

  def respond(socket, answer)
    case answer
    in :hang then sleep
    in :not_http then socket.write("SSH-2.0-OpenSSH_9.6\r\n\r\n")
    in :cut_off then socket.write("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n{") && socket.close
    in :trickle_headers
      "HTTP/1.1 200 OK\r\nX-Padding: #{"a" * 50}".each_char { |char| socket.write(char) && sleep(0.2) }
    in :trickle_body
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n")
      50.times { socket.write(" ") && sleep(0.2) }
    in [status, headers, body]
      lines = headers.merge("Content-Length" => body.bytesize).map { |name, value| "#{name}: #{value}\r\n" }
      socket.write("HTTP/1.1 #{status} Status\r\n#{lines.join}\r\n#{body}")
    end
  end
end
