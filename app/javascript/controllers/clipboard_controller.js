import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { text: String }

  async copy() {
    try {
      await navigator.clipboard.writeText(this.textValue)
      this.element.textContent = "Copied"
    } catch {
      this.element.textContent = "Select and copy manually"
    }
    clearTimeout(this.timer)
    this.timer = setTimeout(() => { this.element.textContent = "Copy" }, 2500)
  }

  disconnect() {
    clearTimeout(this.timer)
  }
}
