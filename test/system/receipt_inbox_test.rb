require "application_system_test_case"

class ReceiptInboxTest < ApplicationSystemTestCase
  setup do
    sign_in @user = users(:family_admin)
  end

  test "opens receipt capture directly from the phone dashboard" do
    page.current_window.resize_to(390, 844)

    visit root_path
    click_link "Capture receipt"

    assert_current_path receipts_path
    assert_selector "h2", text: "Unmatched receipts (0)"
  end

  test "captures a receipt on a phone-sized screen and matches it later" do
    entry = entries(:transaction)
    entry.update!(name: "Historical camera supplies", date: Date.new(2023, 7, 12))
    entry.transaction.update!(category: nil)
    page.current_window.resize_to(390, 844)

    visit receipts_path
    assert_selector "input[name='receipt[camera_file]'][accept='image/*'][capture='environment']", visible: :all
    find("summary", text: "Use phone camera app instead").click
    attach_file "Take photo", Rails.root.join("test/fixtures/files/profile_image.png")
    assert_text "Photo ready. Tap Save receipt below."
    find("summary", text: "Add details (optional)").click
    assert_includes page.evaluate_script("Array.from(document.querySelector('#new_receipt_category_id').options).map(option => option.text)"), "Test"
    page.execute_script("document.querySelector('#new_receipt_category_id').scrollIntoView({ block: 'center' })")
    find("#new_receipt_category_id").select("Test")
    find("select[name='receipt[property_account_id]']").select("123 Maybe Court")
    fill_in "Estimated deductible use (%)", with: "75"
    click_button "Save receipt"

    assert_selector "h2", text: "Unmatched receipts (1)"
    receipt = Receipt.find_by!(name: "profile_image.png")
    assert receipt.file.attached?
    assert_nil receipt.transaction_id
    assert_includes page.current_url, "receipt_id=#{receipt.id}"
    assert_equal "#receipt-#{receipt.id}", page.evaluate_script("window.location.hash")
    assert_link "Show all receipts", href: receipts_path
    assert_equal categories(:one), receipt.category
    assert_equal accounts(:property), receipt.property_account
    assert_equal BigDecimal("75"), receipt.deductible_use_percentage

    within "article#receipt-#{receipt.id}" do
      assert_selector "details[open] input[name='receipt[name]']"
    end

    fill_in "Find a transaction to match", with: "Historical camera"
    within "#unmatched-receipts" do
      click_button "Search"
    end
    within "article", text: "profile_image.png" do
      option = find("select[name='transaction_id'] option", text: /Historical camera supplies/)
      option.select_option
      option.ancestor("form").find("button[type='submit']").click
    end

    assert_selector "h2", text: "Matched receipts (1)"
    assert_equal entry.transaction, receipt.reload.matched_transaction
    assert_equal categories(:one), entry.transaction.reload.category
    assert_equal BigDecimal("75"), entry.transaction.deductible_use_percentage
    assert receipt.file.attached?
  end

  test "captures a smaller photo inside the page without opening the phone camera app" do
    page.current_window.resize_to(390, 844)
    visit receipts_path
    page.execute_script(<<~JS)
      const source = document.createElement("canvas");
      source.width = 640;
      source.height = 960;
      const context = source.getContext("2d");
      context.fillStyle = "white";
      context.fillRect(0, 0, 640, 960);
      context.fillStyle = "black";
      context.font = "48px sans-serif";
      context.fillText("TEST RECEIPT", 30, 100);
      window.testReceiptCamera = source;
      window.testCameraRequests = [];
      localStorage.removeItem("sure-receipt-preferred-camera");
      Object.defineProperty(navigator, "mediaDevices", {
        configurable: true,
        value: {
          getUserMedia: async (constraints) => {
            window.testCameraRequests.push(constraints);
            return source.captureStream(1);
          },
          enumerateDevices: async () => [
            { kind: "videoinput", deviceId: "ultra", label: "Ultra wide" },
            { kind: "videoinput", deviceId: "main", label: "Main camera" }
          ]
        }
      });
      Object.defineProperty(HTMLVideoElement.prototype, "videoWidth", { configurable: true, get: () => 640 });
      Object.defineProperty(HTMLVideoElement.prototype, "videoHeight", { configurable: true, get: () => 960 });
      HTMLVideoElement.prototype.play = () => Promise.resolve();
      Object.getPrototypeOf(context).drawImage = function() {
        this.fillStyle = "white";
        this.fillRect(0, 0, this.canvas.width, this.canvas.height);
      };
    JS

    click_button "Take photo in Sure"
    assert_selector "[data-receipt-camera-target='panel']:not([hidden])"
    assert_selector "[data-receipt-camera-target='cameraChoice']:not([hidden])"
    assert_equal "main", page.evaluate_script("window.testCameraRequests.at(-1).video.deviceId.exact")
    find("#receipt-camera-select").select("Ultra wide")
    assert_equal "ultra", page.evaluate_script("window.testCameraRequests.at(-1).video.deviceId.exact")
    click_button "Cancel camera"
    click_button "Take photo in Sure"
    assert_equal "ultra", page.evaluate_script("window.testCameraRequests.at(-1).video.deviceId.exact")
    find("#receipt-camera-select").select("Main camera")
    assert_equal "main", page.evaluate_script("window.testCameraRequests.at(-1).video.deviceId.exact")
    assert_selector "[data-receipt-camera-target='panel']:not([hidden])"
    click_button "Use this photo"
    assert_text "Photo ready. Tap Save receipt below."
    assert_selector "img[data-receipt-camera-target='preview']:not([hidden])"
    assert_match(/^data:image\/jpeg;base64,/, page.evaluate_script("document.querySelector(\"img[data-receipt-camera-target='preview']\").src"))
    assert_equal "image/jpeg", page.evaluate_script("document.querySelector(\"input[name='receipt[camera_file]']\").files[0].type")

    click_button "Save receipt"
    assert_selector "h2", text: "Unmatched receipts (1)"
    receipt = Receipt.order(:created_at).last
    assert receipt.file.attached?
    assert_operator receipt.file.blob.byte_size, :<, 1.megabyte
  end

  test "explains when the phone camera returns without a photo" do
    page.current_window.resize_to(390, 844)
    visit receipts_path
    page.execute_script(<<~JS)
      sessionStorage.setItem("sure-receipt-camera-pending", String(Date.now()));
      window.location.reload();
    JS

    assert_text "No photo was returned by the phone camera. Try Take photo in Sure or choose an existing photo."
    find("summary", text: "Use phone camera app instead").click
    attach_file "Take photo", Rails.root.join("test/fixtures/files/profile_image.png")
    assert_text "Photo ready. Tap Save receipt below."
    assert_no_text "No photo was returned by the phone camera."
  end

  test "shows gross property shares on a phone without changing receipt activity" do
    property = accounts(:property)
    alex = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    sam = @user.family.financial_entities.create!(name: "Sam", kind: "personal")
    @user.family.property_ownership_periods.create!(property_account: property, financial_entity: alex,
      share_bps: 6000, start_on: Date.new(2026, 7, 1))
    @user.family.property_ownership_periods.create!(property_account: property, financial_entity: sam,
      share_bps: 4000, start_on: Date.new(2026, 7, 1))
    receipt = File.open(Rails.root.join("test/fixtures/files/profile_image.png")) do |file|
      @user.family.receipts.create!(user: @user, name: "House supplies", property_account: property,
        purchased_on: Date.new(2026, 7, 2), recorded_amount: BigDecimal("10.01"), amount_currency: "AUD",
        file: { io: file, filename: "profile_image.png", content_type: "image/png" })
    end

    page.current_window.resize_to(390, 844)
    visit receipts_path

    within "article", text: "House supplies" do
      assert_text "Property ownership reference"
      assert_text "Alex: 60% · AUD $6.01"
      assert_text "Sam: 40% · AUD $4.00"
      assert_text "Gross and recorded-use amounts are arithmetic references, not tax claims."
    end
    assert_nil receipt.reload.financial_entity_id
    assert_nil receipt.deductible_use_percentage
  end

  test "shows local OCR suggestions without refreshing the receipt inbox" do
    receipt = File.open(Rails.root.join("test/fixtures/files/profile_image.png")) do |file|
      @user.family.receipts.create!(
        user: @user, name: "profile_image.png", extraction_status: "pending",
        file: { io: file, filename: "profile_image.png", content_type: "image/png" }
      )
    end
    frame = "turbo-frame#receipt_extraction_#{receipt.id}"
    page.current_window.resize_to(390, 844)

    visit receipts_path
    assert_selector frame, text: /Reading receipt locally/

    receipt.update!(extraction_status: "complete", suggested_name: "BUNNINGS WAREHOUSE", suggested_amount: 27.45)

    assert_selector frame, text: /Suggested receipt total: 27.45/, wait: 10
    assert_selector "#{frame} form[data-turbo-frame='_top']"
    within frame do
      click_button "Confirm suggested details"
    end

    assert_no_selector "#{frame} form[data-turbo-frame='_top']"
    assert_equal BigDecimal("27.45"), receipt.reload.recorded_amount
    assert_equal "BUNNINGS WAREHOUSE", receipt.name
  end
end
