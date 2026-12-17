class ApplicationMailer < ActionMailer::Base
  include ApplicationHelper
  prepend_view_path "app/views/mailers"
  default from: "no-reply@rideshare.lsa.umich.edu",
          to: "lsa-rideshare-admins@umich.edu",
          subject: "Mail from the LSA Rideshare App"
  layout "mailer"

  protected

  def mail(headers = {})
    headers[:reply_to] ||= reply_to_email
    super(headers)
  end

  private

  def reply_to_email
    unit = params[:reservation]&.program&.unit || params[:unit]
    unit ||= Unit.find_by(id: params[:unit_id]) if params[:unit_id].present?
    return Unit::DEFAULT_NOTIFICATION_EMAIL unless unit.present?
    unit.notification_email
  end

end
