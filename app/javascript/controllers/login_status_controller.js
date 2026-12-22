import { Controller } from "@hotwired/stimulus"
import consumer from "channels/consumer"

export default class extends Controller {
  static targets = ["state", "errorBox"]
  static values = {
    loginRequestId: Number,
    statusUrl: String
  }

  connect() {
    this.active = true
    this.completed = false
    this.subscription = consumer.subscriptions.create(
      { channel: "LoginRequestStatusChannel", login_request_id: this.loginRequestIdValue },
      { received: (payload) => this.handlePayload(payload) }
    )
    // Login may finish before the subscription is ready or during a reconnect.
    this.fallbackTimer = setInterval(() => this.checkStatus(), 3000)
    this.checkStatus()
  }

  disconnect() {
    this.active = false
    this.stopFallback()
    this.subscription?.unsubscribe()
  }

  stopFallback() {
    if (!this.fallbackTimer) return

    clearInterval(this.fallbackTimer)
    this.fallbackTimer = null
  }

  async checkStatus() {
    if (!this.active || this.completed || this.checking) return
    this.checking = true
    try {
      const response = await fetch(this.statusUrlValue, {
        headers: { Accept: "application/json" }
      })
      if (!this.active || this.completed) return
      if (!response.ok) {
        this.showError("Could not check login status.")
        return
      }

      const payload = await response.json()
      this.handlePayload(payload)
    } catch (_error) {
      if (this.active && !this.completed) this.showError("Temporary connection issue while checking status.")
    } finally {
      this.checking = false
    }
  }

  handlePayload(payload) {
    if (!this.active || this.completed) return
    this.errorBoxTarget.classList.add("hidden")
    this.stateTarget.textContent = this.humanStatus(payload.status)

    if (payload.status === "succeeded" && payload.finalize_url) {
      this.completed = true
      this.stopFallback()
      window.location.assign(payload.finalize_url)
      return
    }

    if (payload.status === "failed") {
      this.completed = true
      this.stopFallback()
      this.showError(payload.error_message || "Authentication failed.")
    }
  }

  humanStatus(status) {
    switch (status) {
      case "pending":
        return "Waiting for KSeF..."
      case "succeeded":
        return "Completed. Redirecting..."
      case "failed":
        return "Authentication failed."
      default:
        return "Processing..."
    }
  }

  showError(message) {
    this.errorBoxTarget.textContent = message
    this.errorBoxTarget.classList.remove("hidden")
    this.stateTarget.textContent = "Failed."
  }
}
