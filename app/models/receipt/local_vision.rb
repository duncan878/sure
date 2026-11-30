require "net/http"

class Receipt::LocalVision
  HOST = "host.docker.internal"
  PORT = 8765

  def self.call(path, content_type:)
    token = ENV["VISION_OCR_TOKEN"]
    return if token.blank?

    request = Net::HTTP::Post.new("/ocr")
    request["Authorization"] = "Bearer #{token}"
    request["Content-Type"] = content_type
    request.body = File.binread(path)

    connection = Net::HTTP.new(HOST, PORT, nil)
    connection.open_timeout = 2
    connection.read_timeout = 45
    response = connection.request(request)
    return response.body if response.is_a?(Net::HTTPSuccess) && response.body.present?

    Rails.logger.warn("Local Vision OCR unavailable: HTTP #{response.code}")
    nil
  rescue StandardError => error
    Rails.logger.warn("Local Vision OCR unavailable: #{error.class.name}")
    nil
  end
end
