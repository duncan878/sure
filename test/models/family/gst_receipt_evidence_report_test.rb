require "test_helper"

class Family::GstReceiptEvidenceReportTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @business = @family.financial_entities.create!(name: "GST activity", kind: "business")
  end

  test "groups confirmed purchase dates by July to June quarter and keeps unconfirmed dates separate" do
    make_receipt("July", purchased_on: Date.new(2026, 7, 15), gst_shown_amount_aud: 2.5)
    make_receipt("October zero", purchased_on: Date.new(2026, 10, 1), gst_shown_amount_aud: 0)
    make_receipt("January blank", purchased_on: Date.new(2027, 1, 30))
    make_receipt("June", purchased_on: Date.new(2027, 6, 30), gst_shown_amount_aud: 4)
    make_receipt("OCR date only", suggested_purchased_on: Date.new(2027, 5, 1), gst_shown_amount_aud: 1)
    make_receipt("Earlier year", purchased_on: Date.new(2026, 6, 30), gst_shown_amount_aud: 49)

    report = Family::GstReceiptEvidenceReport.new(family: @family, user: @user, start_year: 2026)

    assert_equal [ "1", "2", "3", "4", "unconfirmed" ], report.rows.map(&:quarter)
    assert_equal [ 1, 1, 1, 1, 1 ], report.rows.map(&:receipt_count)
    assert_equal [ 2.5, 0, 0, 4, 1 ], report.rows.map(&:gst_shown_aud)
    assert_equal [ 0, 0, 1, 0, 0 ], report.rows.map(&:gst_unrecorded_count)
    assert_equal [ "June" ], report.filtered_receipts("4").map(&:name)
    assert_equal [ "OCR date only" ], report.filtered_receipts("unconfirmed").map(&:name)
  end

  test "entity filter uses activity rather than payment account ownership" do
    make_receipt("Business", purchased_on: Date.new(2026, 8, 1), gst_shown_amount_aud: 3,
      financial_entity: @business)
    make_receipt("Personal", purchased_on: Date.new(2026, 8, 2), gst_shown_amount_aud: 5)
    transaction = transactions(:one)
    transaction.entry.update!(date: Date.new(2026, 8, 3))
    transaction.update!(financial_entity: @business)
    make_receipt("Matched business", purchased_on: Date.new(2027, 7, 3), gst_shown_amount_aud: 2,
      matched_transaction: transaction)

    report = Family::GstReceiptEvidenceReport.new(family: @family, user: @user, start_year: 2026,
      entity: @business)

    assert_equal [ "Matched business", "Business" ], report.filtered_receipts.map(&:name)
    assert_equal 5, report.rows.first.gst_shown_aud
    assert_equal 2, report.rows.first.receipt_count
  end

  test "a family member sees only their own receipt evidence" do
    make_receipt("Admin receipt", purchased_on: Date.new(2026, 8, 1), gst_shown_amount_aud: 3)
    member = users(:family_member)
    make_receipt("Member receipt", purchased_on: Date.new(2026, 8, 2), gst_shown_amount_aud: 4,
      user: member)

    report = Family::GstReceiptEvidenceReport.new(family: @family, user: member, start_year: 2026)

    assert_equal [ "Member receipt" ], report.filtered_receipts.map(&:name)
    assert_equal 4, report.rows.first.gst_shown_aud
  end

  private

    def make_receipt(name, **attributes)
      @family.receipts.create!({ user: @user, name:, recorded_amount: 50, amount_currency: "AUD",
        file: { io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png" } }.merge(attributes))
    end
end
