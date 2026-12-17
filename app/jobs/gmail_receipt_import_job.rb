class GmailReceiptImportJob < ApplicationJob
  queue_as :low_priority

  def perform(connection)
    GmailReceiptImporter.new(connection).call
  end
end
