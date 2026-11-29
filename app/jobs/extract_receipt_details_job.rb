class ExtractReceiptDetailsJob < ApplicationJob
  queue_as :low_priority

  def perform(receipt)
    return unless receipt.file.attached?

    details = Receipt::DetailsParser.call(Receipt::TextExtractor.call(receipt))
    receipt.update!(
      extraction_status: "complete",
      suggested_name: details[:name],
      suggested_purchased_on: details[:date],
      suggested_amount: details[:amount],
      suggested_gst_amount_aud: details[:gst]
    )
  rescue StandardError => error
    Rails.logger.warn("Receipt extraction failed for #{receipt.id}: #{error.class.name}")
    receipt.update!(extraction_status: "failed")
  end
end
