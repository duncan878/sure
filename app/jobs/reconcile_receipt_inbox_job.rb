class ReconcileReceiptInboxJob < ApplicationJob
  queue_as :low_priority

  def perform(family)
    Receipt::InboxReconciler.call(family)
  end
end
