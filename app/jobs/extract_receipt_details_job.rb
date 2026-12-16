class ExtractReceiptDetailsJob < ApplicationJob
  queue_as :low_priority

  def perform(receipt)
    return unless receipt.file.attached?

    details = Receipt::DetailsParser.call(Receipt::TextExtractor.call(receipt))
    if details[:gst].nil? && details[:amount]
      focused_text = Receipt::TextExtractor.totals_text(receipt)
      details[:gst] = Receipt::DetailsParser.gst_from_totals_text(focused_text, total: details[:amount]) if focused_text.present?
    end
    receipt.update!(
      extraction_status: "complete",
      suggested_name: details[:name],
      suggested_supplier_abn: details[:supplier_abn],
      suggested_purchased_on: details[:date],
      suggested_amount: details[:amount],
      suggested_gst_amount_aud: details[:gst]
    )
  rescue StandardError => error
    Rails.logger.warn("Receipt extraction failed for #{receipt.id}: #{error.class.name}")
    receipt.update!(extraction_status: "failed")
  end
end
