# frozen_string_literal: true

# Answers each request at once, on the caller's thread, the way the last #serve said. A hung request is held until
# the spec releases it. It also stands in for the Transport class, keeping what the provider builds it with.
class FakeTransport
  Response = Satee::OpenFeature::Provider::Transport::Response
  Failure = Satee::OpenFeature::Provider::Transport::Failure
  Unread = Satee::OpenFeature::Provider::Transport::Unread

  attr_reader :etags, :uri, :user_agent

  def new(uri, user_agent:)
    @uri = uri
    @user_agent = user_agent
    self
  end

  def initialize
    @etags = []
    @held = []
    hang
  end

  def serve_file(body, etag:)
    @answer = ->(sent) { (sent == etag) ? Response.new(status: 304, etag:, body: "", retry_after: nil) : Response.new(status: 200, etag:, body:, retry_after: nil) }
  end

  def serve_status(status, retry_after: nil)
    @answer = ->(_etag) { status_response(status, retry_after:) }
  end

  def fail_with(error_class)
    @answer = ->(_etag) { Failure.new(error_class:) }
  end

  def hang
    @answer = nil
  end

  def report_defect(error)
    @answer = ->(_etag) { Satee::OpenFeature::Provider::Defect.from(error) }
  end

  def answer_with(result)
    @answer = ->(_etag) { result }
  end

  # Raises from #get itself, as a defect in the provider's own request code would.
  def break_with(error)
    @answer = ->(_etag) { raise error }
  end

  # Answers the oldest held request, as a response that arrives late.
  def release_status(status)
    release(status_response(status))
  end

  def release_file(body, etag:)
    release(Response.new(status: 200, etag:, body:, retry_after: nil))
  end

  def get(etag:, unwanted_etag: nil, &on_finish)
    @etags << etag
    return @held << [on_finish, unwanted_etag] unless @answer

    on_finish.call(as_transport_would(@answer.call(etag), unwanted_etag))
  end

  private

  def release(result)
    on_finish, unwanted_etag = @held.shift
    on_finish.call(as_transport_would(result, unwanted_etag))
  end

  def as_transport_would(result, unwanted_etag)
    case result
    in Response[status: 200, etag:] if unwanted_etag && etag == unwanted_etag then Unread.new
    else result
    end
  end

  # A callable retry_after is read when the response is sent.
  def status_response(status, retry_after: nil)
    Response.new(status:, etag: nil, body: "", retry_after: retry_after.respond_to?(:call) ? retry_after.call : retry_after)
  end
end
