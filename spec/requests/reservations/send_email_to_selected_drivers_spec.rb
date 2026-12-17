require 'rails_helper'

RSpec.describe "ReservationsController#send_email_to_selected_drivers", type: :request do
  let!(:unit) { create(:unit) }
  let!(:other_unit) { create(:unit) }
  let!(:term) { create(:term) }
  let!(:instructor) { create(:manager, mvr_status: "Approved until 2030-01-01", phone_number: "734-555-0100") }
  let!(:program) { create(:program, unit: unit, term: term, instructor: instructor) }
  let!(:approved_student) { create(:student, program: program, mvr_status: "Approved until 2030-01-01", phone_number: "734-555-0101") }
  let!(:admin_user) { create(:user) }

  let(:base_params) do
    { term_id: term.id, unit_id: unit.id, program_id: "", subject: "Hello", message: "<div>Test message</div>" }
  end

  before do
    stub_admin_access(admin_user, unit)
    mock_login(admin_user)
    ActionMailer::Base.deliveries.clear
  end

  describe "GET email_to_drivers" do
    it "renders the search form" do
      get email_to_drivers_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-controller="driversfilter"', "Get Drivers")
      expect(response.body).not_to include("csv_link")
    end

    it "lists approved drivers after a search" do
      get email_to_drivers_path(term_id: term.id, unit_id: unit.id, program_id: "", commit: "Get Drivers")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(approved_student.uniqname, %q(action="/selected_drivers"))
    end

    it "does not list approved drivers without a phone number" do
      no_phone_student = create(:student, program: program, mvr_status: "Approved until 2030-01-01", phone_number: "")

      get email_to_drivers_path(term_id: term.id, unit_id: unit.id, program_id: "", commit: "Get Drivers")

      expect(no_phone_student.reload.phone_number).to be_nil
      expect(response.body).to include(approved_student.uniqname)
      expect(response.body).not_to include(no_phone_student.uniqname)
    end

    it "shows an alert instead of drivers for a unit the user does not belong to" do
      other_program = create(:program, unit: other_unit, term: term, title: "Other Unit Program")
      other_student = create(:student, program: other_program, mvr_status: "Approved until 2030-01-01")

      get email_to_drivers_path(term_id: term.id, unit_id: other_unit.id, program_id: "", commit: "Get Drivers")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Please select a valid unit and term.")
      expect(response.body).not_to include(other_student.uniqname, other_program.title)
    end

    it "shows an alert for a term that does not exist" do
      get email_to_drivers_path(term_id: 0, unit_id: unit.id, program_id: "", commit: "Get Drivers")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Please select a valid unit and term.")
      expect(response.body).not_to include(%q(action="/selected_drivers"))
    end
  end

  def recipients
    ActionMailer::Base.deliveries.flat_map(&:to)
  end

  it "emails the selected approved drivers and sends an admin copy" do
    post send_email_to_selected_drivers_path, params: base_params.merge(
      selected_drivers: { Student: [approved_student.uniqname], Instructor: [instructor.uniqname] }
    )

    expect(response).to have_http_status(:see_other)
    expect(flash[:notice]).to eq("Emails were sent.")
    expect(recipients).to include("#{approved_student.uniqname}@umich.edu", "#{instructor.uniqname}@umich.edu")
    expect(recipients).to include(Unit::DEFAULT_NOTIFICATION_EMAIL)
    expect(ActionMailer::Base.deliveries.size).to eq(3)
  end

  it "creates an email log row for each recipient" do
    expect {
      post send_email_to_selected_drivers_path, params: base_params.merge(
        selected_drivers: { Student: [approved_student.uniqname], Instructor: [instructor.uniqname] }
      )
    }.to change(EmailLog, :count).by(3)

    logs = EmailLog.where(sent_from_model: "Unit", record_id: unit.id, email_type: "to_selected_drivers")
    expect(logs.pluck(:sent_to)).to contain_exactly("#{approved_student.uniqname}@umich.edu", "#{instructor.uniqname}@umich.edu")
    expect(logs.pluck(:sent_by).uniq).to eq([User.find_by(uniqname: admin_user.uniqname).id])
    expect(logs.pluck(:sent_at)).to all(be_present)

    admin_log = EmailLog.find_by(sent_from_model: "Unit", record_id: unit.id, email_type: "admin_to_selected_drivers")
    expect(admin_log.sent_to).to eq(Unit::DEFAULT_NOTIFICATION_EMAIL)
    expect(admin_log.sent_by).to eq(User.find_by(uniqname: admin_user.uniqname).id)
  end

  it "sends nothing when no drivers are selected" do
    post send_email_to_selected_drivers_path, params: base_params.merge(
      selected_drivers: { Student: [""] }
    )

    expect(response).to have_http_status(:see_other)
    expect(flash[:alert]).to eq("Please select at least one driver.")
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it "sends nothing for a unit the user does not belong to" do
    post send_email_to_selected_drivers_path, params: base_params.merge(
      unit_id: other_unit.id, selected_drivers: { Student: [approved_student.uniqname] }
    )

    expect(response).to have_http_status(:see_other)
    expect(flash[:alert]).to eq("Please select a valid unit and term.")
    expect(ActionMailer::Base.deliveries).to be_empty
  end
end
