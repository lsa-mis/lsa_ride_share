module ApprovedDriversQuery
  extend ActiveSupport::Concern

  private

    # SQL for all approved drivers (students, instructors, managers) for a term and unit,
    # optionally limited to one program.
    def approved_drivers_sql(term_id, unit_id, program_id = nil)
      term_id = term_id.to_i
      unit_id = unit_id.to_i
      program_filter = program_id.present? ? " AND programs.id = #{program_id.to_i}" : ""

      "SELECT students.first_name || ' ' || students.last_name AS driver_name,
        students.uniqname as uniqname, 
        programs.title AS program, 'Student' AS driver_type,
        students.mvr_status,
        students.canvas_course_complete_date,
        students.meeting_with_admin_date
        FROM programs AS programs
        JOIN students AS students ON programs.id = students.program_id
        WHERE programs.term_id = #{term_id} AND programs.unit_id = #{unit_id}
          AND students.mvr_status LIKE 'Approved%'
          AND students.canvas_course_complete_date IS NOT NULL 
          AND students.meeting_with_admin_date IS NOT NULL
          AND students.phone_number IS NOT NULL#{program_filter}
      UNION
        SELECT managers.first_name || ' ' || managers.last_name AS driver_name,
        managers.uniqname as uniqname,
        programs.title AS program, 'Instructor' AS driver_type,
        managers.mvr_status,
        managers.canvas_course_complete_date,
        managers.meeting_with_admin_date
        FROM programs AS programs
        JOIN managers AS managers ON programs.instructor_id = managers.id
        WHERE programs.term_id = #{term_id} AND programs.unit_id = #{unit_id}
          AND managers.mvr_status LIKE 'Approved%'
          AND managers.canvas_course_complete_date IS NOT NULL 
          AND managers.meeting_with_admin_date IS NOT NULL
          AND managers.phone_number IS NOT NULL#{program_filter}
      UNION
        SELECT (managers.first_name || ' ' || managers.last_name) AS driver_name,
        managers.uniqname as uniqname,
        programs.title AS program, 'Manager' AS driver_type,
        managers.mvr_status,
        managers.canvas_course_complete_date,
        managers.meeting_with_admin_date
        FROM programs AS programs
        JOIN managers_programs ON programs.id = managers_programs.program_id
        JOIN managers AS managers ON managers.id = managers_programs.manager_id
        WHERE programs.term_id = #{term_id} AND programs.unit_id = #{unit_id}
          AND managers.mvr_status LIKE 'Approved%'
          AND managers.canvas_course_complete_date IS NOT NULL 
          AND managers.meeting_with_admin_date IS NOT NULL
          AND managers.phone_number IS NOT NULL#{program_filter}
      ORDER BY program, driver_type, driver_name"
    end
end
