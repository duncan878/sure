class GmailReceiptConnectionsController < ApplicationController
  before_action :require_non_guest!

  def create
    return redirect_to receipts_path, alert: t("sure_family.gmail_receipts.not_configured") unless GmailReceiptConnection.configured?

    state = SecureRandom.urlsafe_base64(32)
    session[:gmail_receipt_oauth_state] = state
    redirect_to GmailReceiptClient.authorization_url(state), allow_other_host: true
  end

  def callback
    state = session.delete(:gmail_receipt_oauth_state)
    unless state.present? && params[:state].present? && ActiveSupport::SecurityUtils.secure_compare(state, params[:state].to_s)
      return redirect_to receipts_path, alert: t("sure_family.gmail_receipts.state_mismatch")
    end
    return redirect_to receipts_path, alert: t("sure_family.gmail_receipts.declined") if params[:error].present?
    return redirect_to receipts_path, alert: t("sure_family.gmail_receipts.code_missing") if params[:code].blank?

    credentials = GmailReceiptClient.exchange_code(params[:code])
    refresh_token = credentials["refresh_token"]
    raise GmailReceiptClient::Error, "Gmail did not return permission for ongoing access" if refresh_token.blank?

    mailbox_email = GmailReceiptClient.new(access_token: credentials.fetch("access_token")).profile.fetch("emailAddress")
    connection = Current.user.gmail_receipt_connection || Current.user.build_gmail_receipt_connection(family: Current.family)
    connection.update!(mailbox_email:, refresh_token:, last_synced_at: nil, last_error_code: nil)
    redirect_to receipts_path, notice: t("sure_family.gmail_receipts.connected")
  rescue GmailReceiptClient::Error, KeyError
    redirect_to receipts_path, alert: t("sure_family.gmail_receipts.connection_failed")
  end

  def sync
    connection = Current.user.gmail_receipt_connection
    return redirect_to receipts_path, alert: t("sure_family.gmail_receipts.connect_first") unless connection

    GmailReceiptImportJob.perform_later(connection)
    redirect_to receipts_path, notice: t("sure_family.gmail_receipts.sync_started")
  end

  def destroy
    Current.user.gmail_receipt_connection&.destroy!
    redirect_to receipts_path, notice: t("sure_family.gmail_receipts.disconnected")
  end
end
