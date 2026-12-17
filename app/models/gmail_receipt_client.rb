require "net/http"
require "json"

class GmailReceiptClient
  Error = Class.new(StandardError)
  API_ROOT = "https://gmail.googleapis.com/gmail/v1/users/me".freeze
  TOKEN_URL = "https://oauth2.googleapis.com/token".freeze
  SCOPE = "https://www.googleapis.com/auth/gmail.readonly".freeze
  MAX_RESPONSE_SIZE = 16.megabytes

  def self.authorization_url(state)
    query = {
      client_id: ENV.fetch("GMAIL_CLIENT_ID"), redirect_uri: ENV.fetch("GMAIL_REDIRECT_URI"),
      response_type: "code", scope: SCOPE, access_type: "offline", prompt: "consent", state:
    }
    "https://accounts.google.com/o/oauth2/v2/auth?#{URI.encode_www_form(query)}"
  end

  def self.exchange_code(code)
    token_request(grant_type: "authorization_code", code:, redirect_uri: ENV.fetch("GMAIL_REDIRECT_URI"))
  end

  def self.token_request(parameters)
    uri = URI(TOKEN_URL)
    form = parameters.merge(client_id: ENV.fetch("GMAIL_CLIENT_ID"), client_secret: ENV.fetch("GMAIL_CLIENT_SECRET"))
    request = Net::HTTP::Post.new(uri)
    request.set_form_data(form)
    response = execute(uri, request)
    raise Error, "Google authorization failed" unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body)
  rescue JSON::ParserError
    raise Error, "Google returned invalid authorization data"
  end

  def self.execute(uri, request)
    Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 20) do |http|
      response = http.request(request)
      raise Error, "Google response is too large" if response.body.to_s.bytesize > MAX_RESPONSE_SIZE

      response
    end
  rescue Timeout::Error, Net::HTTPBadResponse, SocketError, EOFError, IOError, SystemCallError, OpenSSL::SSL::SSLError
    raise Error, "Gmail network request failed"
  end

  def initialize(connection: nil, access_token: nil)
    @connection = connection
    @access_token = access_token
  end

  def profile
    get("profile")
  end

  def labels
    get("labels").fetch("labels", [])
  end

  def messages(label_id:, page_token: nil)
    get("messages", labelIds: label_id, maxResults: 100, pageToken: page_token)
  end

  def message(id)
    get("messages/#{safe_id(id)}", format: "full")
  end

  def attachment(message_id, attachment_id)
    get("messages/#{safe_id(message_id)}/attachments/#{safe_id(attachment_id)}")
  end

  private

    def safe_id(value)
      id = value.to_s
      raise Error, "Invalid Gmail identifier" unless id.match?(/\A[A-Za-z0-9_-]+\z/)

      id
    end

    def get(path, query = {})
      uri = URI("#{API_ROOT}/#{path}")
      uri.query = URI.encode_www_form(query.compact) if query.compact.any?
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{access_token}"
      response = self.class.execute(uri, request)
      raise Error, "Gmail request failed (HTTP #{response.code})" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    rescue JSON::ParserError
      raise Error, "Gmail returned invalid data"
    end

    def access_token
      @access_token ||= self.class.token_request(grant_type: "refresh_token", refresh_token: @connection.refresh_token).fetch("access_token")
    end
end
