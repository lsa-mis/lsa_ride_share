import SystemreportController from "controllers/systemreport_controller"

// Filters for the Email to Drivers page (unit, term, program).
// Reuses the program dropdown logic from systemreport and skips its CSV/report-type parts.
export default class extends SystemreportController {
  connect() {}

  submitForm(event) {
    let error_text = document.getElementById('error_text')
    error_text.innerHTML = ""
    if (this.termTarget.value == "" || this.unitTarget.value == "") {
      error_text.innerHTML = "Please select required fields ( * )"
      event.preventDefault()
    }
  }

  clearFilters() {
    Turbo.visit(window.location.pathname)
  }
}
