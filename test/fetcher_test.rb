# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fixture_server"

class FetcherTest < Minitest::Test
  Fetcher = OpenFeature::Satee::Fetcher

  def setup
    @server = FixtureServer.new
  end

  def teardown
    @server.close
  end

  def fetch(etag: nil, timeout: 2, path: FixtureServer::PATH, base_url: @server.base_url)
    Fetcher.new(base_url:, path:).get(etag:, timeout:)
  end

  def test_downloads_the_file_with_its_etag
    response = fetch
    assert_equal [200, FixtureServer.etag_of(FixtureServer::EXAMPLE), FixtureServer::EXAMPLE.b],
      [response.status, response.etag, response.body]
    refute response.unchanged?
  end

  def test_sends_only_the_provider_name_and_version_about_itself
    fetch
    headers = @server.requests.last.headers
    assert_equal "satee-openfeature-ruby/#{OpenFeature::Satee::VERSION}", headers["user-agent"]
    assert_equal %w[accept accept-encoding host user-agent], headers.keys.sort
  end

  def test_revalidates_with_the_held_etag
    response = fetch(etag: FixtureServer.etag_of(FixtureServer::EXAMPLE))
    assert_equal 304, response.status
    assert response.unchanged?
    assert_equal FixtureServer.etag_of(FixtureServer::EXAMPLE), @server.requests.last.headers["if-none-match"]
  end

  def test_skips_the_body_of_a_200_that_carries_the_held_etag
    @server.serve(FixtureServer::EXAMPLE, etag: '"held"', ignore_if_none_match: true)
    response = fetch(etag: '"held"')
    assert_equal [200, nil], [response.status, response.body]
    assert response.unchanged?
  end

  def test_joins_the_base_url_without_doubling_slashes
    fetch(base_url: "#{@server.base_url}//")
    assert_equal FixtureServer::PATH, @server.requests.last.path
  end

  def test_returns_other_statuses_without_a_body
    @server.respond_with(500)
    response = fetch
    assert_equal [500, nil], [response.status, response.body]
    refute response.unchanged?
    assert_equal 404, fetch(path: "/v1/#{"0" * 32}/flags.json").status
  end

  def test_refuses_a_file_over_4_mib_with_or_without_a_length
    big = "{" + " " * (4 * 1024 * 1024) + "}"
    [false, true].each do |chunked|
      @server.serve(big, chunked:)
      error = assert_raises(OpenFeature::Satee::FlagFileError) { fetch }
      assert_equal "file is larger than 4 MiB", error.message
    end
  end

  def test_takes_a_file_of_exactly_4_mib
    exact = "{" + " " * (4 * 1024 * 1024 - 2) + "}"
    @server.serve(exact, chunked: true)
    assert_equal 4 * 1024 * 1024, fetch.body.bytesize
  end

  def test_gives_up_on_a_request_that_outlasts_its_timeout
    @server.respond_slowly(1)
    assert_raises(Timeout::Error) { fetch(timeout: 0.2) }
  end

  def test_gives_up_on_a_body_that_keeps_arriving_past_the_timeout
    @server.stream_endlessly(every: 0.05)
    started = now
    assert_raises(Fetcher::RequestTimeout) { fetch(timeout: 0.3) }
    assert_operator now - started, :<, 0.6
  end

  def test_leaves_the_body_of_an_error_or_an_unchanged_file_unread
    [{status: 500}, {status: 200, etag: '"held"'}].each do |response|
      @server.stream_endlessly(**response)
      started = now
      assert_nil fetch(etag: '"held"', timeout: 5).body
      assert_operator now - started, :<, 1
    end
  end

  def test_refuses_a_timeout_that_would_switch_the_deadline_off
    [nil, 0, -1, Float::INFINITY].each { |timeout| assert_raises(ArgumentError) { fetch(timeout:) } }
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def test_keeps_the_url_out_of_inspect
    refute_includes Fetcher.new(base_url: @server.base_url, path: FixtureServer::PATH).inspect, "e87ce875"
  end
end
