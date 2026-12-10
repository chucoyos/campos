import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["motive", "replacement"]

  connect() {
    this.toggleReplacement()
  }

  toggleReplacement() {
    const required = this.motiveTarget.value === "01"
    this.replacementTarget.hidden = !required
    const input = this.replacementTarget.querySelector("input")
    input.required = required
    if (!required) input.value = ""
  }
}
