require "test_helper"

class Receipt::LocalVisionTest < ActiveSupport::TestCase
  test "does not contact the Mac bridge without a token" do
    ClimateControl.modify(VISION_OCR_TOKEN: nil) do
      Net::HTTP.expects(:new).never

      assert_nil Receipt::LocalVision.call(Rails.root.join("test/fixtures/files/profile_image.png"), content_type: "image/png")
    end
  end

  test "sends an image only to the local authenticated bridge" do
    image_path = Rails.root.join("test/fixtures/files/profile_image.png")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.body = "SHOP\nTOTAL $12.34\n"
    response.instance_variable_set(:@read, true)
    connection = mock("local vision connection")
    connection.expects(:open_timeout=).with(2)
    connection.expects(:read_timeout=).with(45)
    connection.expects(:request).with do |request|
      request.path == "/ocr" && request["Authorization"] == "Bearer local-test-token" &&
        request["Content-Type"] == "image/png" && request.body == File.binread(image_path)
    end.returns(response)

    ClimateControl.modify(VISION_OCR_TOKEN: "local-test-token") do
      Net::HTTP.expects(:new).with("host.docker.internal", 8765, nil).returns(connection)

      assert_equal "SHOP\nTOTAL $12.34\n", Receipt::LocalVision.call(image_path, content_type: "image/png")
    end
  end

  test "falls back when the Mac bridge is unavailable" do
    ClimateControl.modify(VISION_OCR_TOKEN: "local-test-token") do
      Net::HTTP.expects(:new).raises(Errno::ECONNREFUSED)

      assert_nil Receipt::LocalVision.call(Rails.root.join("test/fixtures/files/profile_image.png"), content_type: "image/png")
    end
  end
end
