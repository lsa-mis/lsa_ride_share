class ReservationsController < ApplicationController
  include ApprovedDriversQuery

  before_action :auth_user
  before_action :set_calendar_reservations, only: %i[ index week_calendar ]
  before_action :set_reservation, only: %i[ show edit update
    finish_reservation update_passengers send_reservation_updated_email cancel_reason cancel_reservation cancel_recurring_reservation
    add_drivers_later approve_all_recurring edit_long ]
  before_action :set_terms_and_units
  before_action :set_programs
  before_action :set_cars, only: %i[ new new_long get_available_cars get_available_cars_long ]
  before_action :set_number_of_seats, only: %i[ new new_long create edit edit_long ]

  # GET /reservations or /reservations.json
  def index
    authorize @reservations
  end

  def week_calendar
    @no_car = false
    authorize Reservation
    @hour_begin = UnitPreference.find_by(name: "reservation_time_begin", unit_id: @unit_id).value.split(":").first.to_i - 1
    @hour_end = UnitPreference.find_by(name: "reservation_time_end", unit_id: @unit_id).value.split(":").first.to_i + 12
    authorize @reservations
    @week_calendar_reservations = @reservations.to_a
    @no_car_reservations_by_day = Hash.new(false)
    @unavailable_cars_by_day = Hash.new { |hash, key| hash[key] = [] }
    @week_calendar_reservations.each do |reservation|
      if reservation.car_id.nil?
        reservation.start_time.to_date.upto(reservation.end_time.to_date) do |date|
          @no_car_reservations_by_day[date] = true
        end
      end

      car = reservation.car
      next unless car&.status_unavailable?

      @unavailable_cars_by_day[reservation.start_time.to_date] << car
    end
    @unavailable_cars_by_day.each_value(&:uniq!)
    @cars = Car.available.where(unit_id: @unit_id).order(:car_number)
    @date_range = Date.today.beginning_of_week..Date.today.end_of_week
    @dates = @date_range.to_a
  end

  def day_reservations
    @reservations = Reservation.where(program: Program.where(unit_id: session[:unit_ids]))
    @day = params[:date].to_date
    @day_reservations = @reservations.where("(start_time BETWEEN ? AND ?) OR (start_time < ? AND end_time > ?)", @day.beginning_of_day, @day.end_of_day, @day.end_of_day, @day.beginning_of_day).order(:start_time)
    authorize @day_reservations
  end

  def canceled_reservations
    @terms = Term.sorted

    if params[:unit_id].present?
      @programs = Program.where(unit_id: params[:unit_id])
    else
      @programs = Program.where(unit_id: session[:unit_ids])
    end
    @programs = @programs.data(params[:term_id]).includes(:term, :courses)
    program_ids = @programs.pluck(:id)
    if program_ids.empty?
      @canceled_reservations = Reservation.none.page(params[:page])
    else
      @canceled_reservations = Reservation.canceled.includes(:car, :program, :site).where(program_id: program_ids)
    end

    if params[:program_id].present?
      @canceled_reservations = @canceled_reservations.where(program_id: params[:program_id])
    end

    @canceled_reservations = @canceled_reservations.order(updated_at: :desc).page(params[:page])
    updater_ids = @canceled_reservations.map(&:updated_by).compact.uniq
    @user_names_by_id = if updater_ids.any?
      User.where(id: updater_ids).index_with(&:display_name_email).transform_keys(&:id)
    else
      {}
    end

    authorize @canceled_reservations
  end

  def selected_reservations
    authorize Reservation
    unless params[:res_ids].present?
      redirect_to day_reservations_path(params[:day]), alert: "Please select at least one reservation."
      return
    end
    @selected_reservations = params[:res_ids].keys.join(',')
    @day = params[:day]
    render :email_form, status: 422
  end

  def email_to_drivers
    authorize Reservation
    # values used by the system_reports/filter_form partial
    @report_type = "approved_drivers"
    @show_program_filter = true
    @terms = Term.sorted
    @term_id = params[:term_id].present? ? params[:term_id].to_i : Term.current.first&.id
    @unit_id = params[:unit_id].to_i if params[:unit_id].present?
    @programs = Program.where(unit_id: @unit_id || session[:unit_ids]).data(@term_id).order(:title)

    if params[:commit] && @unit_id && @term_id
      unit = @units.find(@unit_id)
      term = Term.find(@term_id)
      records = ActiveRecord::Base.connection.exec_query(approved_drivers_sql(term.id, unit.id, params[:program_id]))
      @headers = records.columns
      @data = records.rows
      @metrics = { ' ' => "Approved Drivers for #{unit.name} #{term.name}", 'Total' => records.count }
    end
  end

  def selected_drivers
    authorize Reservation
    report_params = { term_id: params[:term_id], unit_id: params[:unit_id], program_id: params[:program_id],
                      commit: "Run Report", format: "html" }
    @selected_drivers = selected_drivers_params(:drivers)
    if @selected_drivers.blank?
      redirect_to email_to_drivers_path(report_params), alert: "Please select at least one driver."
      return
    end
    @term_id = params[:term_id]
    @unit_id = params[:unit_id]
    @program_id = params[:program_id]
    render :email_form, status: 422
  end

  def send_email_to_selected_drivers
    authorize Reservation
    message = params[:message]
    subject = params[:subject]
    report_params = { term_id: params[:term_id], unit_id: params[:unit_id], program_id: params[:program_id],
                      commit: "Run Report", format: "html" }

    # only the user's own units
    unit = @units.find_by(id: params[:unit_id])
    term = Term.find_by(id: params[:term_id])
    if unit.nil? || term.nil?
      redirect_to email_to_drivers_path(report_params), alert: "Please select a valid unit and term.", status: :see_other
      return
    end
    unit_id = unit.id

    # { "Student" => [uniqnames], "Instructor" => [uniqnames], "Manager" => [uniqnames] }
    selected = selected_drivers_params(:selected_drivers)
    selected_drivers_students = Array(selected["Student"])
    selected_drivers_managers = Array(selected["Instructor"]) + Array(selected["Manager"])
    if selected_drivers_students.empty? && selected_drivers_managers.empty?
      redirect_to email_to_drivers_path(report_params), alert: "Please select at least one driver.", status: :see_other
      return
    end

    # { student.uniqname => student.name, ... }
    selected_drivers_students_hash = {}
    Student.where(uniqname: selected_drivers_students).each do |student|
      selected_drivers_students_hash[student.uniqname] ||= student.name
    end
    # { manager.uniqname => manager.name, ... }
    selected_drivers_managers_hash = {}
    Manager.where(uniqname: selected_drivers_managers.uniq).each do |manager|
      selected_drivers_managers_hash[manager.uniqname] ||= manager.name
    end

    selected_drivers_students_hash.merge(selected_drivers_managers_hash).each do |uniqname, name|
      ReservationMailer.with(unit_id: unit_id, uniqname: uniqname, name: name, subject: subject, message: message, user: current_user).to_selected_drivers.deliver_now
    end
    ReservationMailer.with(unit_id: unit_id,subject: subject, message: message, user: current_user).to_selected_drivers_copy_to_admin(selected_drivers_students_hash, selected_drivers_managers_hash).deliver_now
    redirect_to email_to_drivers_path(report_params), notice: "Emails were sent.", status: :see_other
  end

  def import_reservations_page
    if params[:unit_id].present?
      @unit_id = params[:unit_id]
    elsif session[:unit_ids]&.count == 1
      @unit_id = session[:unit_ids].first
    end
    authorize Reservation
  end

  def import_reservations
    authorize Reservation
    errors = 0
    unit_id = params[:unit_id]
    upload_file = params[:file]
    return redirect_to request.referer, alert: 'No file added.' unless upload_file.present?
    return redirect_to request.referer, alert: 'Only CSV files allowed.' unless valid_csv_files?(upload_file)
    return redirect_to request.referer, alert: 'CSV file is missing required headers. Please use the provided template.' unless valid_headers?(upload_file)

    import_result = ReservationImportService.new(upload_file, unit_id, current_user).call
    create_import_log_record(import_result, unit_id)
    errors = import_result[:errors]

    if errors > 0
      flash[:alert] = "Import finished with #{errors} error(s). Please check unit emails and reports for details"
    else
      flash[:notice] = "Import finished successfully. Email was sent to the unit's notification email."
    end
    # send email to the admin with the import results
    ReservationMailer.with(import_result: import_result, user: current_user, unit_id: unit_id).import_reservations_report.deliver_now
    redirect_to request.referer
  end

  def send_email_to_selected_reservations
    @selected_reservations = params[:selected_reservations].split(',').map(&:to_i)
    subject = params[:subject]
    message = params[:message]
    day = params[:day].to_date
    authorize Reservation
    @selected_reservations.each do |id|
      reservation = Reservation.find(id)
      ReservationMailer.with(reservation: reservation, subject: subject, message: message, user: current_user).to_selected_reservations.deliver_now
    end
    ReservationMailer.with(subject: subject, message: message, user: current_user).to_selected_reservations_copy_to_admin(@selected_reservations).deliver_now
    redirect_to day_reservations_path(day), notice: "Emails were sent.", status: :see_other 
  end

  # GET /reservations/1 or /reservations/1.json
  def show
    @passengers = @reservation.passengers + @reservation.passengers_managers
    @email_log_entries = EmailLog.where(sent_from_model: "Reservation", record_id: @reservation.id).order(created_at: :desc)
    authorize @reservation
  end

  # GET /reservations/new
  def new
    @reservation = Reservation.new
    @term_id = Term.current.present? ? Term.current[0].id : nil
    authorize @reservation
    if is_manager?
      @program = Program.find(params[:program_id])
      get_data_for_program(@program)
    elsif is_student?
      @program = Student.find(params[:student_id]).program
      get_data_for_program(@program)
    elsif params[:unit_id].present?
      @unit_id = params[:unit_id]
      @min_date = DateTime.now
    else
      flash.now[:alert] = 'You must select a unit first.'
      render turbo_stream: turbo_stream.update("flash", partial: "layouts/notification")
    end
    if params[:day_start].present?
      @day_start = params[:day_start].to_date
    else
      @day_start = default_reservation_for_students(@unit_id)
    end
    if params[:term_id].present?
      @term_id = params[:term_id]
    end
    if @term_id.present? && @unit_id.present?
      @programs = Program.includes(:term, :courses).where(unit_id: @unit_id, term: @term_id).order(:title, :catalog_number, :class_section)
    end
    if params[:car_id].present?
      @car_id = params[:car_id]
    end
    if params[:start_time].present?
      @start_time = params[:start_time]
    elsif @day_start == Date.today
      @start_time = unit_beginning_of_day(@day_start, @unit_id)
      if @start_time < DateTime.now
        @start_time = Time.at(((DateTime.now + 450.second).to_f / 15.minute).round * 15.minute).to_datetime
        @end_time = @start_time + 15.minute
      end
    end
    if is_admin?
      @sites = []
    end
    @until_date = max_day_for_reservation(@unit_id)
    @reservation.start_time = @day_start
  end

  def new_long
    new
    if params[:day_end].present?
      @day_end = params[:day_end].to_date
    else
      @day_end = @day_start + 1.day
    end
    @reservation.end_time = @day_end
  end

  # GET /reservations/1/edit
  def edit
    @day_start = @reservation.start_time.to_date
    @unit_id = @reservation.program.unit.id
    @term_id = @reservation.program.term.id
    @car_id = @reservation.car_id
    @start_time = (@reservation.start_time + 15.minute).to_datetime.to_s
    @end_time = (@reservation.end_time - 15.minute).to_datetime.to_s
    @number_of_people_on_trip = @reservation.number_of_people_on_trip
    @cars = Car.available.where(unit_id: @unit_id).order(:car_number)
    @sites = @reservation.program.sites
  end

  def edit_long
    edit
    @day_end = @reservation.end_time.to_date
  end

  def get_available_cars
    if params[:unit_id].present?
      @unit_id = params[:unit_id]
    end
    if params[:day_start].present?
      @day_start = params[:day_start].to_date
    end
    if params[:number].present?
      @cars = @cars.where("number_of_seats >= ?", params[:number]).order(:car_number)
    end
    if params[:start_time].present?
      @start_time = params[:start_time]
      unless @day_start == @start_time.to_date
        @start_time = combine_day_and_time(@day_start, @start_time)
      end
    end
    if params[:end_time].present?
      @end_time = params[:end_time]
      unless @day_start == @end_time.to_date
        @end_time = combine_day_and_time(@day_start, @end_time)
      end
    end
    if ((@end_time.to_datetime - @start_time.to_datetime) * 24 * 60).to_i > 30
      @reserv_begin = @start_time.to_datetime
      @reserv_end = @end_time.to_datetime
      range = @reserv_begin..@reserv_end
      @cars = available_cars(@cars, range)
    end
    if params[:until_date].present?
      @until_date = params[:until_date]
    else
      @until_date = max_day_for_reservation(@unit_id)
    end
    authorize Reservation
  end

  def get_available_cars_long
    if params[:unit_id].present?
      @unit_id = params[:unit_id]
    end
    if params[:day_start].present?
      @day_start = params[:day_start].to_date
    end
    if params[:day_end].present?
      @day_end = params[:day_end].to_date
      if @day_start >= @day_end
        @day_end = @day_start + 1.day
      end
    end
    if params[:start_time].present?
      @start_time = params[:start_time]
      unless @day_start == @start_time.to_date
        @start_time = combine_day_and_time(@day_start, @start_time)
      end
    end
    if params[:end_time].present?
      @end_time = params[:end_time]
      unless @day_end == @end_time.to_date
        @end_time = combine_day_and_time(@day_end, @end_time)
      end
    end
    if params[:number].present?
      @cars = @cars.where("number_of_seats >= ?", params[:number]).order(:car_number)
    end
    # same range (with 15 minutes before and after) that create checks for conflicts
    @cars = available_cars(@cars, (@start_time.to_datetime - 15.minute)..(@end_time.to_datetime + 15.minute))
    if params[:until_date].present?
      @until_date = params[:until_date]
    else
      @until_date = max_day_for_reservation(@unit_id)
    end
    authorize Reservation
  end

  def list_of_available_cars(unit_id, day_start, number, start_time, end_time)
    cars = Car.available.data(unit_id).order(:car_number)
    cars = cars.where("number_of_seats >= ?", number)
    
    if ((end_time.to_datetime - start_time.to_datetime) * 24 * 60).to_i > 30
      range = start_time.to_datetime..end_time.to_datetime
    else
      range = day_start.beginning_of_day..day_start.end_of_day
    end
      cars = available_cars(cars, range)
      return cars
  end

  def no_car_all_times
    if params[:unit_id].present?
      @unit_id = params[:unit_id]
    end
    if params[:day_start].present?
      @day_start = params[:day_start].to_date
    end
    @day_start = params[:day_start].to_date
    @start_time = combine_day_and_time(@day_start, params[:start_time])
    @end_time = combine_day_and_time(@day_start, params[:end_time])
    @cars = []
    authorize Reservation
  end

  # POST /reservations or /reservations.json
  def create
    @reservation = Reservation.new(reservation_params)
    if params[:car_id].present?
      @reservation.car_id = params[:car_id]
      @car_id = params[:car_id]
    end
    @reservation.start_time = (params[:start_time]).to_datetime - 15.minute
    @reservation.end_time = (params[:end_time]).to_datetime + 15.minute
    @reservation.number_of_people_on_trip = params[:number_of_people_on_trip]
    @reservation.until_date = params[:until_date]
    @reservation.reserved_by = current_user.id
    authorize @reservation
    # check for conflicts
    if available?(@reservation.car, @reservation.start_time..@reservation.end_time)
      if @reservation.save
        unless is_admin?
          if is_manager?
            driver_manager = Manager.find_by(uniqname: current_user.uniqname)
            @reservation.update(driver_manager_id: driver_manager.id)
          elsif is_student?
            driver = Student.find_by(program_id: @reservation.program_id, uniqname: current_user.uniqname)
            @reservation.update(driver_id: driver.id)
          end
        end
        @students = @reservation.program.students 
        redirect_to add_drivers_and_passengers_path(@reservation), notice: "Please add drivers."
      else
        @program = Program.find(params[:reservation][:program_id])
        @term_id = params[:term_id]
        @sites = @program.sites.order(:title)
        @number_of_people_on_trip = params[:number_of_people_on_trip]
        @day_start = params[:day_start].to_date
        @unit_id = params[:unit_id]
        @car_id = params[:car_id]
        @start_time = params[:start_time]
        @end_time = params[:end_time]
        @until_date = params[:until_date]
        @cars = list_of_available_cars(@unit_id, @day_start, @number_of_people_on_trip, @start_time, @end_time)
        render :new, status: :unprocessable_entity
      end
    else
      flash[:alert] = "There is a conflict with another reservation. Please select different time."
      @program = Program.find(params[:reservation][:program_id])
      @term_id = params[:term_id]
      @sites = @program.sites.order(:title)
      @number_of_people_on_trip = params[:number_of_people_on_trip]
      @day_start = params[:day_start].to_date
      @unit_id = params[:unit_id]
      @car_id = params[:car_id]
      @start_time = params[:start_time]
      @end_time = params[:end_time]
      @until_date = params[:until_date]
      @cars = list_of_available_cars(@unit_id, @day_start, @number_of_people_on_trip, @start_time, @end_time)
      if params[:day_end].present?
        @day_end = params[:day_end].to_date
        render :new_long, status: :unprocessable_entity
      else 
        render :new, status: :unprocessable_entity
      end
    end
  end

  def edit_change_day
    if params[:unit_id].present?
      @unit_id = params[:unit_id]
    end
    if params[:day_start].present?
      @day_start = params[:day_start].to_date
      @start_time = combine_day_and_time(@day_start, params[:start_time])
      @end_time = combine_day_and_time(@day_start, params[:end_time])
    end
    @cars = Car.available.where(unit_id: @unit_id).order(:car_number)
    authorize Reservation
  end

  def change_start_end_day
    if params[:unit_id].present?
      @unit_id = params[:unit_id]
    end
    if params[:day_start].present?
      @day_start = params[:day_start].to_date
      @start_time = combine_day_and_time(@day_start, params[:start_time])
    end
    if params[:day_end].present?
      @day_end = params[:day_end].to_date
      @end_time = combine_day_and_time(@day_end, params[:end_time])
    end
    authorize Reservation
  end

  # PATCH/PUT /reservations/1 or /reservations/1.json
  def update
    notice = ""
    if params[:reservation].key?(:approved)
      # drivers can update their reservations, but only admins can approve them
      authorize @reservation, :approve?
      if @reservation.update(approve_params)
        ReservationMailer.with(reservation: @reservation, user: current_user).car_reservation_approved.deliver_now unless @reservation.approved == false
        redirect_to reservation_path(@reservation), notice: "Reservation was updated."
        return
      else
        flash.now[:alert] = 'Error approving the reservation'
        render turbo_stream: turbo_stream.update("flash", partial: "layouts/notification")
        return
      end
    end
    if params[:recurring] == "true"
      recurring_reservation = RecurringReservation.new(@reservation)
      update_params = {}
      update_params["site_id"] = reservation_params[:site_id]
      update_params["updated_by"] = reservation_params[:updated_by]
      update_params["car_id"] = params[:car_id] if params.key?(:car_id)
      update_params["number_of_people_on_trip"] = params[:number_of_people_on_trip]
      start_time = params[:start_time].to_datetime - 15.minute
      end_time = params[:end_time].to_datetime + 15.minute
      notice = "This and all following recurring reservations were updated."
      if is_admin?
        alert = recurring_reservation.update_this_and_following(update_params, start_time, end_time, true)
        redirect_to reservation_path(@reservation), notice: notice, alert: alert
      else
        alert = recurring_reservation.update_this_and_following(update_params, start_time, end_time, false)
        if alert == ""
          ReservationMailer.with(reservation: @reservation, user: current_user, recurring: true).car_reservation_updated(admin: true).deliver_now
          @email_log_entries = EmailLog.where(sent_from_model: "Reservation", record_id: @reservation.id).order(created_at: :desc)
          redirect_to reservation_path(@reservation), notice: notice
        else
          # for students and managers - don't save if there is a conflict
          alert += " please select a different time or ask admins to edit the reservation."
          @programs = Program.includes(:term, :courses).where(unit_id: session[:unit_ids]).order(:title, :catalog_number, :class_section)
          @number_of_seats = 1..Car.available.maximum(:number_of_seats)
          @number_of_people_on_trip = Reservation.find(params[:id]).number_of_people_on_trip
          @day_start = @reservation.start_time.to_date
          @unit_id = params[:unit_id]
          @cars = Car.available.where(unit_id: @unit_id).order(:car_number)
          @sites = @reservation.program.sites
          @car_id = @reservation.car_id
          @start_time = params[:start_time]
          @end_time = params[:end_time]
          flash.now[:alert] = alert
          if params[:day_end].present?
            @day_end = params[:day_end].to_date
            render :edit_long, status: :unprocessable_entity
          else 
            render :edit, status: :unprocessable_entity
          end
          return
        end
      end
    else
      if @reservation.recurring.present?
        # edit recurring reservation as stahd-alone; remotve it from the list of recurring reservations
        recurring_reservation = RecurringReservation.new(@reservation)
        alert = recurring_reservation.remove_from_list
        if alert == ""
          notice = " Reservation was removed from the list of recurring reservations."
        else
          redirect_to reservation_path(@reservation), alert: "Reservation was not updated." + alert
          return
        end
      end
      @reservation.attributes = reservation_params
      @reservation.car_id = params[:car_id]
      @reservation.start_time = params[:start_time].to_datetime - 15.minute
      @reservation.end_time = params[:end_time].to_datetime + 15.minute
      @reservation.number_of_people_on_trip = params[:number_of_people_on_trip]
      # check if updated reservation has conflict with existing resertvations
      previously_conflicting = conflicting_reservations(Car.find_by(id: @reservation.car_id_was), @reservation.start_time_was..@reservation.end_time_was, @reservation.id).to_a
      conflicting = conflicting_reservations(@reservation.car, @reservation.start_time..@reservation.end_time, @reservation.id)
      no_conflict = conflicting.blank?
      if no_conflict
        alert = ""
        @reservation.status = nil
      elsif !no_conflict && is_admin?
        alert = " There is a conflict with another reservation on " + show_date_with_month_name(@reservation.start_time) + "."
        @reservation.status = CONFLICT_STATUS
      else
        alert = " There is a conflict with another reservation on " + show_date_with_month_name(@reservation.start_time) + ". Please select a different time or ask admins to edit the reservation."
      end
      # for admins - always save && display message about conflict
      # for non admins - save if there is no conflict
      if is_admin? || !is_admin? && no_conflict
        saved = Reservation.transaction do
          @reservation.save!
          conflicting.each { |conflicting_reservation| conflicting_reservation.update!(status: CONFLICT_STATUS) }
          clear_resolved_conflicts(previously_conflicting - conflicting.to_a)
          true
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved => e
          unless e.record == @reservation
            @reservation.errors.add(:base, "Could not update the conflict status of reservation #{e.record.id}: " + e.record.errors.full_messages.join(', '))
          end
          raise ActiveRecord::Rollback
        end
        if saved
          unless is_admin?
            ReservationMailer.with(reservation: @reservation, user: current_user, recurring: false).car_reservation_updated(admin: true).deliver_now
            @email_log_entries = EmailLog.where(sent_from_model: "Reservation", record_id: @reservation.id).order(created_at: :desc)
          end
          redirect_to reservation_path(@reservation), notice: "Reservation was successfully updated." + notice, alert: alert
        else
          @programs = Program.includes(:term, :courses).where(unit_id: session[:unit_ids]).order(:title, :catalog_number, :class_section)
          @number_of_seats = 1..Car.available.maximum(:number_of_seats)
          @number_of_people_on_trip = Reservation.find(params[:id]).number_of_people_on_trip
          @day_start = params[:day_start].to_date
          @unit_id = params[:unit_id]
          @cars = Car.available.where(unit_id: @unit_id).order(:car_number)
          @sites = @reservation.program.sites
          @car_id = @reservation.car_id
          @start_time = params[:start_time]
          @end_time = params[:end_time]
          if params[:day_end].present?
            @day_end = params[:day_end].to_date
            render :edit_long, status: :unprocessable_entity
          else 
            render :edit, status: :unprocessable_entity
          end
        end
      else
        # for students and managers - don't save if there is a conflict
        @programs = Program.includes(:term, :courses).where(unit_id: session[:unit_ids]).order(:title, :catalog_number, :class_section)
        @number_of_seats = 1..Car.available.maximum(:number_of_seats)
        @number_of_people_on_trip = Reservation.find(params[:id]).number_of_people_on_trip
        @day_start = params[:day_start].to_date
        @unit_id = params[:unit_id]
        @cars = Car.available.where(unit_id: @unit_id).order(:car_number)
        @sites = @reservation.program.sites
        @car_id = @reservation.car_id
        @start_time = params[:start_time]
        @end_time = params[:end_time]
        flash.now[:alert] = alert
        if params[:day_end].present?
          @day_end = params[:day_end].to_date
          render :edit_long, status: :unprocessable_entity
        else 
          render :edit, status: :unprocessable_entity
        end
        return
      end
    end
  end

  def send_reservation_updated_email
    authorize @reservation
    if params[:recurring] == "true"
      recurring = true
      note = "Email about updating this and following reservations was sent."
    else
      recurring = false
      note = "Email about updating this reservation was sent."
    end
    ReservationMailer.with(reservation: @reservation, user: current_user, recurring: recurring).car_reservation_updated(admin: false).deliver_now
    @email_log_entries = EmailLog.where(sent_from_model: "Reservation", record_id: @reservation.id).order(created_at: :desc)
    redirect_to reservation_path(@reservation), notice: note
  end

  def add_non_uofm_passengers
    @reservation = Reservation.find(params[:reservation_id])
    authorize @reservation
    respond_to do |format|
      if params[:recurring] == "true"
        recurring_reservation = RecurringReservation.new(@reservation)
        reservations_to_update = recurring_reservation.get_following
        Reservation.where(id: reservations_to_update).update_all(non_uofm_passengers_params.to_h)
      else
        @reservation.update(non_uofm_passengers_params)
      end
      @reservation = Reservation.find(params[:reservation_id])
      @passengers = @reservation.passengers
      @students = @reservation.program.students.order(:last_name) - @passengers
      @students.delete(@reservation.driver)
      @passengers_managers = @reservation.passengers_managers
      @managers = @reservation.program.managers.to_a
      @managers << @reservation.program.instructor
      @managers = @managers - @passengers_managers
      @managers.delete(@reservation.driver_manager)
      format.turbo_stream { render :add_non_uofm_passenger }
    end
  end

  def add_drivers_later
    notice = "Reservation was created, but confirmation email was not sent."
    alert = "Send email manually after adding drivers. "
    if @reservation.recurring.present?
      if @reservation.recurring.present?
        recurring_reservation = RecurringReservation.new(@reservation)
        conflict_days_message = recurring_reservation.create_all
      end
        notice = "Recurring Reservations were created, but confirmation email was not sent."
        alert += conflict_days_message
    end
    redirect_to reservation_path(@reservation), notice: notice, alert: alert
  end

  def finish_reservation
    if @reservation.recurring.present?
      recurring_reservation = RecurringReservation.new(@reservation)
      conflict_days_message = recurring_reservation.create_all
      recurring = true
      notice = "Recurring reservations were created."
    else
      recurring = false
      notice = "Reservation was created."
    end
    ReservationMailer.with(reservation: @reservation, user: current_user, recurring: recurring).car_reservation_confirmation(conflict_days_message).deliver_now
    ReservationMailer.with(reservation: @reservation, user: current_user, recurring: recurring).car_reservation_created(conflict_days_message).deliver_now
    if recurring and conflict_days_message.present?
      alert = conflict_days_message
      if is_admin?
        alert += " drivers and passengers are notified. Please contact them in regards to the conflicts."
      else
        alert += " an email was sent to admins, and they will be in contact with you in regards to the conflicts."
      end
    end
    redirect_to reservation_path(@reservation), notice: notice, alert: alert
  end

  def update_passengers
    notice = ""
    alert = ""
    if params["recurring"] == "true"
      recurring = true
      notice = "Passengers list was updated for this and following recurring reservations."
    else
      recurring = false
      notice = "Passengers list was updated."
      if @reservation.recurring.present?
        recurring_reservation = RecurringReservation.new(@reservation)
        alert = recurring_reservation.remove_from_list
        if alert == ""
          notice += " Reservation was removed from the list of recurring reservations."
        end
      end
    end
    ReservationMailer.with(reservation: @reservation, user: current_user, recurring: recurring).car_reservation_update_passengers.deliver_now
    redirect_to reservation_path(@reservation), notice: notice, alert: alert
  end

  # add a reson to canceled reservations - modal form
  def cancel_reason
    @cancel_type = params[:cancel_type]
  end

  # soft cancel reservations - set canceled field to true, delete drivers and passengers, send email
  def cancel_reservation
    unless @reservation.vehicle_report.present?
      recurring = false
      create_cancel_emails
      if @reservation.passengers.present?
        @reservation.passengers.delete_all
      end
      if @reservation.passengers_managers.present?
        @reservation.passengers_managers.delete_all
      end
      reason_for_cancellation = params[:reason_for_cancellation]
      ReservationMailer.with(reservation: @reservation, user: current_user, recurring: recurring).car_reservation_cancel_admin(@cancel_passengers, @cancel_emails, reason_for_cancellation).deliver_now
      if @reservation.driver_id.present? || @reservation.driver_manager_id.present? 
        ReservationMailer.with(reservation: @reservation, user: current_user, recurring: recurring).car_reservation_cancel_driver(@cancel_passengers, @cancel_emails, reason_for_cancellation).deliver_now
      end
      begin
        conflicting_peers = conflicting_reservations(@reservation.car, @reservation.start_time..@reservation.end_time, @reservation.id).to_a
        if @reservation.update(canceled: true, reason_for_cancellation: reason_for_cancellation, driver_id: nil, driver_manager_id: nil, updated_by: current_user.id)
          clear_resolved_conflicts(conflicting_peers)
        end
        if is_admin?
          start_date = @reservation.start_time.to_date
          redirect_to reservations_url(start_date: start_date), notice: "Reservation was canceled."

        elsif is_manager?
          redirect_to welcome_pages_manager_url, notice: "Reservation was canceled."
          
        elsif is_student?
          redirect_to welcome_pages_student_url, notice: "Reservation was canceled."
          
        end
      rescue StandardError => e
        raise ActiveRecord::Rollback
        return false
      end
    else
      flash.now[:alert] = "The reservation has a vehicle report and can't be canceled."
      @email_log_entries = EmailLog.where(sent_from_model: "Reservation", record_id: @reservation.id).order(created_at: :desc)
      render :show, status: :unprocessable_entity
    end
  end

  def cancel_recurring_reservation
    recurring_reservation = RecurringReservation.new(@reservation)
    cancel_type = params[:cancel_type]
    reason_for_cancellation = params[:reason_for_cancellation]
    case cancel_type
    when "one"
      result = recurring_reservation.get_one_to_cancel
      cancel_message = ""
      recurring = false
    when "following"
      result = recurring_reservation.get_following_to_cancel
      recurring = true
      cancel_message = "This reservation and all the following recurring reservations "
    end
    result_with_vehicle_reports = result.select { |id| Reservation.find(id).vehicle_report.present?}
    if result_with_vehicle_reports.present?
      if cancel_type == "one"
        alert = "The reservation has a vehicle report and can't be canceled."
      else
        alert = "This and Following Reservations can't be canceled because vehicle reports exist for #{result_with_vehicle_reports}. To cancel this reservation click 'Cancel This Reservation' button."
      end
      flash.now[:alert] = alert
      @email_log_entries = EmailLog.where(sent_from_model: "Reservation", record_id: @reservation.id).order(created_at: :desc)
      render :show, status: :unprocessable_entity
    else
      create_cancel_emails
      ReservationMailer.with(reservation: @reservation, user: current_user, recurring: recurring).car_reservation_cancel_admin(@cancel_passengers, @cancel_emails, reason_for_cancellation, cancel_message, cancel_type).deliver_now
      if @reservation.driver_id.present? || @reservation.driver_manager_id.present? 
        ReservationMailer.with(reservation: @reservation, user: current_user, recurring: recurring).car_reservation_cancel_driver(@cancel_passengers, @cancel_emails, reason_for_cancellation, cancel_message, cancel_type).deliver_now
      end
      recurring_reservation.destroy_passengers(result)
      authorize @reservation
      conflicting_peers = Reservation.where(id: result).flat_map do |reservation|
        conflicting_reservations(reservation.car, reservation.start_time..reservation.end_time, reservation.id).to_a
      end.uniq.reject { |peer| result.include?(peer.id) }
      if Reservation.where(id: result).update_all(canceled: true, reason_for_cancellation: reason_for_cancellation, driver_id: nil, driver_manager_id: nil, updated_by: current_user.id, prev: nil, next: nil, updated_at: Time.now)
        clear_resolved_conflicts(conflicting_peers)
        if is_admin?
          start_date = @reservation.start_time.to_date
          redirect_to reservations_url(start_date: start_date), notice: "Selected Reservation(s) were canceled."
        elsif is_manager?
          redirect_to welcome_pages_manager_url, notice: "Selected Reservation(s) were canceled."
        elsif is_student?
          redirect_to welcome_pages_student_url, notice: "Selected Reservation(s) were canceled."
        end
      else
        flash.now[:alert] = "Error canceling reservations"
        @email_log_entries = EmailLog.where(sent_from_model: "Reservation", record_id: @reservation.id).order(created_at: :desc)
        render :show, status: :unprocessable_entity
      end
    end
  end

  def approve_all_recurring
    recurring_reservation = RecurringReservation.new(@reservation)
    result = recurring_reservation.get_all_reservations
    note = ""
    result.each do |id|
      if Reservation.find(id).update(approved: true)
        ReservationMailer.with(reservation: Reservation.find(id), user: current_user).car_reservation_approved.deliver_now
      else
        note += "Reservation #{id} was not approved. "
      end
    end
    if note == ""
      note = "All recurring reservations were approved."
      redirect_to reservation_path(@reservation), notice: note
    else
      redirect_to reservation_path(@reservation), alert: note
    end
  end

  private
    # Use callbacks to share common setup or constraints between actions.

    def valid_headers?(upload_file)      
      begin
        # Read the CSV file and get the headers from the second row (index 1)
        csv_data = CSV.read(upload_file.path)
        file_headers = csv_data[1] # Second row contains headers
        
        # Check if all expected headers are present
        return (expected_reservation_import_headers - file_headers).empty?
      rescue CSV::MalformedCSVError, StandardError => e
        Rails.logger.error "Error reading CSV headers: #{e.message}"
        return false
      end
    end
    
    def create_import_log_record(import_result, unit_id)
      if import_result[:errors] > 0
        status = "completed with errors"
        note = import_result[:note]
      else
        status = "completed"
        note = ["import completed successfully."]
      end
      ImportReservationLog.create(date: DateTime.now, user: current_user.display_name_email, unit_id: unit_id, status: status, note: note)
    end

    def valid_csv_files?(file)
      return false unless file.content_type == 'text/csv'
      return false unless File.extname(file.original_filename).downcase == ".csv"
      true
    end

    def set_calendar_reservations
      start_date = params.fetch(:start_date, Date.today).to_date
      calendar_includes = [:car, :driver, :driver_manager, :site, :passengers, :passengers_managers, { program: [:instructor, :managers] }]
      if session[:unit_ids].count == 1
        @unit_id = session[:unit_ids][0]
        @reservations = Reservation.includes(calendar_includes).where(program: Program.where(unit_id: @unit_id)).where("start_time BETWEEN ? and ? OR end_time BETWEEN ? and ?", start_date.beginning_of_month.beginning_of_week, start_date.end_of_month.end_of_week, start_date.beginning_of_month.beginning_of_week, start_date.end_of_month.end_of_week)
      elsif params[:unit_id].present?
        @unit_id = params[:unit_id]
        @reservations = Reservation.includes(calendar_includes).where(program: Program.where(unit_id: @unit_id)).where("start_time BETWEEN ? and ? OR end_time BETWEEN ? and ?", start_date.beginning_of_month.beginning_of_week, start_date.end_of_month.end_of_week, start_date.beginning_of_month.beginning_of_week, start_date.end_of_month.end_of_week)
      else
        @reservations = Reservation.includes(calendar_includes).where("start_time BETWEEN ? and ? OR end_time BETWEEN ? and ?", start_date.beginning_of_month.beginning_of_week, start_date.end_of_month.end_of_week, start_date.beginning_of_month.beginning_of_week, start_date.end_of_month.end_of_week)
      end
    end
    
    def set_reservation
      @reservation = Reservation.unscoped.find(params[:id])
      authorize @reservation
    end

    # Selected drivers grouped by driver_type: { "Student" => ["uniqname1", ...], "Manager" => [...] }
    def selected_drivers_params(key)
      params.fetch(key, {}).permit(Student: [], Instructor: [], Manager: []).to_h
        .transform_values { |uniqnames| uniqnames.compact_blank.uniq }
        .compact_blank
    end

    def set_terms_and_units
      @terms = Term.current_and_future
      @units = Unit.where(id: session[:unit_ids]).order(:name)
    end

    def set_programs
      @programs = Program.includes(:term, :courses).where(unit_id: session[:unit_ids]).order(:title)
    end

    def set_cars
      @cars = Car.available.data(params[:unit_id]).order(:car_number)
    end

    def set_number_of_seats
      @number_of_seats = 1..Car.available.maximum(:number_of_seats)
    end

    def get_data_for_program(program)
      @unit_id = program.unit_id
      @term_id = program.term.id
      @sites = program.sites.order(:title)
      @cars = @cars.where(unit_id: @unit_id).order(:car_number)
      @min_date = default_reservation_for_students(@unit_id)
      @max_date = max_day_for_reservation(@unit_id)
    end

    def reservation_drivers_emails
      emails = []
      if @reservation.driver.present?
        emails << email_address(@reservation.driver)
      end
      if @reservation.driver_manager.present?
        emails << email_address(@reservation.driver_manager)
      end
      return emails
    end

    def list_of_drivers(reservation)
      drivers = reservation.program.students.eligible_drivers.map { |d| [d.display_name, d.id.to_s + "-student"] }
      if is_admin?
        manager_drivers = reservation.program.managers.eligible_drivers.map { |d| [d.display_name + " (manager)", d.id.to_s + "-manager"] }
        if reservation.program.instructor.can_reserve_car?
          manager_drivers << [reservation.program.instructor.display_name + " (instructor)", reservation.program.instructor_id.to_s + "-manager"]
        end
        drivers.concat manager_drivers
      end
      return drivers
    end

    def reservation_driver(reservation)
      driver = []
      if reservation.driver_id.present?
        driver = [reservation.driver.display_name, reservation.driver_id.to_s + "-student"]
      elsif reservation.driver_manager_id.present?
        driver = [reservation.driver_manager.display_name, reservation.driver_manager_id.to_s + "-manager"]
      else
        nil
      end
    end

    def create_cancel_emails
      students = @reservation.passengers
      managers = @reservation.passengers_managers
      @cancel_passengers = []
      @cancel_emails = []
      if students.present? || managers.present?
        students.each do |s|
          @cancel_passengers << s.name
          @cancel_emails << email_address(s)
        end
        managers.each do |m|
          @cancel_passengers << m.name
          @cancel_emails << email_address(m)
        end
      else
        @cancel_passengers = ["No passengers"]
      end
      if @reservation.program.non_uofm_passengers && @reservation.non_uofm_passengers.present?
        @cancel_passengers << "Non UofM Passengers: " + @reservation.non_uofm_passengers
      end
    end

    # Only allow a list of trusted parameters through.
    # :canceled is not permitted - reservations are canceled only by cancel_reservation and cancel_recurring_reservation
    # :approved is not permitted - only admins approve reservations, through approve_params in update
    def reservation_params
      params.require(:reservation).permit(:status, :start_time, :end_time, :recurring, :driver_id, :driver_manager_id, :driver_phone,
      :number_of_people_on_trip, :program_id, :site_id, :car_id, :reserved_by, :non_uofm_passengers, :number_of_non_uofm_passengers, :until_date, :updated_by, :reason_for_cancellation)
    end

    # the approve switch on the reservation page must not change car, time or other attributes
    def approve_params
      params.require(:reservation).permit(:approved)
    end

    # adding non UofM passengers must not change car, time or other attributes
    def non_uofm_passengers_params
      params.require(:reservation).permit(:number_of_non_uofm_passengers, :non_uofm_passengers)
    end
end
