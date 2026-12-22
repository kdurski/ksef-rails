import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { url: String, interval: Number }

  connect() {
    if (this.intervalValue > 0) this.schedule()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.request?.abort()
  }

  schedule() {
    this.timer = setTimeout(() => this.refresh(), this.intervalValue * 1000)
  }

  async refresh() {
    if (document.hidden) return this.schedule()

    this.request = new AbortController()
    try {
      const response = await fetch(this.urlValue, { signal: this.request.signal })
      if (response.redirected || [401, 403].includes(response.status)) return
      if (response.ok) {
        const page = new DOMParser().parseFromString(await response.text(), "text/html")
        const panel = page.querySelector('[data-controller="sync-progress"]')
        if (panel && this.element.isConnected) {
          // A different tab may have switched the session to another profile.
          if (panel.dataset.profile !== this.element.dataset.profile) return
          this.element.replaceWith(panel)
          return
        }
      }
    } catch (error) {
      if (error.name === "AbortError") return
    }
    this.schedule()
  }
}
