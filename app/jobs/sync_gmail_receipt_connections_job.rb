class SyncGmailReceiptConnectionsJob < ApplicationJob
  queue_as :scheduled

  def perform
    GmailReceiptConnection.find_each do |connection|
      GmailReceiptImportJob.perform_later(connection)
    end
  end
end
