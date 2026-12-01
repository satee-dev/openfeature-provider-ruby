# frozen_string_literal: true

require_relative "../../../support/http_server"

RSpec.describe Satee::OpenFeature::Provider::Transport do
  subject(:transport) { described_class.new(server.uri, user_agent: "satee-openfeature-ruby/9.9.9", timeout: 0.5) }

  let(:server) { HttpServer.new }
  let(:results) { Thread::Queue.new }

  after { server.close }

  def get(etag: nil, unwanted_etag: nil)
    transport.get(etag:, unwanted_etag:) { |result| results << result }
  end

  def result
    results.pop(timeout: 5) or raise "the request did not finish"
  end

  it "asks for the path with GET and its User-Agent, and no If-None-Match without an ETag" do
    server.answer(200, {"ETag" => '"r42"'}, "{}")
    get

    request = server.next_request
    expect(request).to have_attributes(method: "GET", path: server.uri.path)
    expect(request.headers).to include("user-agent" => "satee-openfeature-ruby/9.9.9")
    expect(request.headers).not_to have_key("if-none-match")
    expect(result).to eq(described_class::Response.new(status: 200, etag: '"r42"', body: "{}", retry_after: nil))
  end

  it "sends the ETag it is given as If-None-Match" do
    server.answer(304, {"ETag" => '"r42"'})
    get(etag: '"r42"')

    expect(server.next_request.headers).to include("if-none-match" => '"r42"')
    expect(result).to have_attributes(status: 304, body: "")
  end

  it "takes a 304 that names a compression but has no body" do
    server.answer(304, {"Content-Encoding" => "gzip"})
    get

    expect(result).to have_attributes(status: 304, body: "")
  end

  context "with an unwanted ETag" do
    it "answers a 200 that carries it without reading the body, and closes the connection" do
      server.announce_body(100, {"ETag" => '"broken"'})
      get(etag: '"r42"', unwanted_etag: '"broken"')

      expect(result).to eq(described_class::Unread.new)
      expect(server.next_hang_up(timeout: 1)).to be(true)
    end

    it "still sends the ETag it is given as If-None-Match" do
      server.answer(304, {"ETag" => '"r42"'})
      get(etag: '"r42"', unwanted_etag: '"broken"')

      expect(server.next_request.headers).to include("if-none-match" => '"r42"')
      expect(result).to have_attributes(status: 304)
    end

    it "reads a 200 with another ETag" do
      server.answer(200, {"ETag" => '"r43"'}, "{}")
      get(unwanted_etag: '"broken"')

      expect(result).to eq(described_class::Response.new(status: 200, etag: '"r43"', body: "{}", retry_after: nil))
    end

    it "reads a response of another status that carries it" do
      server.answer(404, {"ETag" => '"broken"'}, "gone")
      get(unwanted_etag: '"broken"')

      expect(result).to eq(described_class::Response.new(status: 404, etag: '"broken"', body: "gone", retry_after: nil))
    end

    it "reads a 200 without an ETag" do
      server.answer(200, {}, "{}")
      get(unwanted_etag: '"broken"')

      expect(result).to have_attributes(status: 200, body: "{}")
    end
  end

  it "passes Retry-After through unparsed" do
    server.answer(429, {"Retry-After" => "7"})
    get

    expect(result).to have_attributes(status: 429, retry_after: "7")
  end

  it "opens a new connection for each request" do
    2.times do
      server.answer(304)
      get
      result
    end

    expect([server.next_request, server.next_request].map(&:connection)).to eq([1, 2])
  end

  it "reports a refused connection as a failure" do
    closed = HttpServer.new
    uri = closed.uri
    closed.close
    described_class.new(uri, user_agent: "test").get(etag: nil) { |failure| results << failure }

    expect(result).to eq(described_class::Failure.new(error_class: Errno::ECONNREFUSED))
  end

  it "reports a response cut off before its body ends as a failure, without retrying it" do
    server.cut_off
    get

    expect(result).to be_a(described_class::Failure)
    expect(server.next_request).not_to be_nil
    expect(server.next_request(timeout: 0.2)).to be_nil
  end

  it "reports an answer that is not HTTP as a failure" do
    server.answer_without_http
    get

    expect(result).to eq(described_class::Failure.new(error_class: Net::HTTPBadResponse))
  end

  it "reports a compressed body that does not decompress as a failure" do
    server.answer(200, {"Content-Encoding" => "gzip"}, "not gzip")
    get

    expect(result).to have_attributes(class: described_class::Failure, error_class: be < Zlib::Error)
  end

  context "when fetching raises an error no network causes" do
    before do
      allow_any_instance_of(Net::HTTP).to receive(:request)
        .and_raise(NoMethodError, "undefined method 'bytesize' for #{server.uri} and #{server.uri.path}")
    end

    it "reports it as a defect, without the URL or its path in the message" do
      get

      expect(result).to eq(Satee::OpenFeature::Provider::Defect.new(
        error_class: NoMethodError,
        message: "undefined method 'bytesize' for [flag file URL] and [flag file path]"
      ))
    end
  end

  it "reports a request with no response within its timeout as a failure" do
    server.hang
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    get

    expect(result).to eq(described_class::Failure.new(error_class: Net::ReadTimeout))
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
  end

  it "ends a request still waiting on a proxy at the timeout, as a failure" do
    server.hang
    saved = ENV.fetch("http_proxy", nil)
    ENV["http_proxy"] = "http://127.0.0.1:#{server.uri.port}"
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    described_class.new(URI("https://flags.example.test/flags.json"), user_agent: "test", timeout: 0.5)
      .get(etag: nil) { |failure| results << failure }

    expect(result).to eq(described_class::Failure.new(error_class: Net::ReadTimeout))
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
    expect(server.next_request.method).to eq("CONNECT")
  ensure
    ENV["http_proxy"] = saved
  end

  it "ends a TLS handshake still stalled at the timeout, and closes its socket" do
    tls = TCPServer.new("127.0.0.1", 0)
    client_closed = Thread.new do
      socket = tls.accept
      socket.readpartial(4096)
      socket.read
    end
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    described_class.new(URI("https://127.0.0.1:#{tls.addr[1]}/flags.json"), user_agent: "test", timeout: 0.5)
      .get(etag: nil) { |failure| results << failure }

    expect(result).to eq(described_class::Failure.new(error_class: Net::OpenTimeout))
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
    expect(client_closed.join(1)).not_to be_nil
  ensure
    client_closed&.kill
    tls&.close
  end

  context "at the body size limit" do
    subject(:transport) { described_class.new(server.uri, user_agent: "test", timeout: 5) }

    let(:limit) { described_class::MAX_BODY_BYTES }

    it "takes a body of exactly the limit" do
      server.answer(200, {}, "x" * limit)
      get

      expect(result.body.bytesize).to eq(limit)
    end

    it "reports a body over the limit as a failure, without a Content-Length to refuse it by" do
      chunks = Array.new(limit / 1024 + 1) { "400\r\n#{"x" * 1024}\r\n" }
      server.answer(200, {"Transfer-Encoding" => "chunked"}, "#{chunks.join}0\r\n\r\n")
      get

      expect(result).to eq(described_class::Failure.new(error_class: described_class::BodyTooLarge))
    end

    it "reports a compressed body that decodes to over the limit as a failure" do
      server.answer(200, {"Content-Encoding" => "gzip"}, Zlib.gzip("x" * (limit + 1)))
      get

      expect(result).to eq(described_class::Failure.new(error_class: described_class::BodyTooLarge))
    end

    it "refuses a Content-Length over the limit without reading the body, and closes the connection" do
      server.announce_body(limit + 1)
      get

      expect(result).to eq(described_class::Failure.new(error_class: described_class::BodyTooLarge))
      expect(server.next_hang_up(timeout: 1)).to be(true)
    end
  end

  it "stops reading a body still arriving at the timeout, as a failure" do
    server.drip_body(100, every: 0.05)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    get

    expect(result).to eq(described_class::Failure.new(error_class: described_class::BodyTooSlow))
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
  end

  it "stops reading a compressed body still arriving at the timeout, though none of it has decoded yet" do
    server.drip_body(100, every: 0.05, gzip: true)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    get

    expect(result).to eq(described_class::Failure.new(error_class: described_class::BodyTooSlow))
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
  end
end
