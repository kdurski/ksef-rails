class ApplicationController < ActionController::Base
  # Choosing a profile uses a server-side KSeF token. Authenticate the person first.
  if Rails.env.production?
    password = File.read(ENV.fetch("KSEF_PASSWORD_FILE", "/run/secrets/ksef_password")).chomp
    raise "KSeF web password cannot be blank" if password.blank?

    http_basic_authenticate_with name: "ksef", password: password, realm: "KSeF"
  end

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  around_action :with_ksef_request_context

  helper_method :current_user_nip, :current_profile_name, :current_environment, :available_profiles

  private

  # Every web request runs inside an explicit KSeF context so library calls
  # can read request-scoped config/client instead of shared global state.
  def with_ksef_request_context
    context = Ksef::Context.new(config: ksef_config)
    Ksef.with_context(context) { yield }
  end

  def current_environment
    return "Unknown" if session[:ksef_host].blank?

    session[:ksef_host].include?("test") ? "Test Env" : "Prod Env"
  end

  def authenticate_session!
    no_store
    return if session[:ksef_profile_id].present? && session_valid?

    expired = session[:ksef_profile_id].present?
    message = expired ? "Session expired. Please log in again." : "Please sign in to continue"
    reset_session if expired
    if request.format.html?
      redirect_to new_session_path, alert: message
    else
      head :unauthorized
    end
  end

  def load_invoice_profile
    @profile = available_profiles.find { |profile| profile.id == session[:ksef_profile_id] }
    return if @profile && @profile.host == session[:ksef_host] &&
      KsefInvoice.normalize_nip(@profile.nip) == KsefInvoice.normalize_nip(current_user_nip)

    render plain: "This profile is no longer available. Sign in again with a configured profile.", status: :forbidden
  end

  def session_valid?
    Time.iso8601(session[:ksef_session_until].to_s) > Time.current
  rescue ArgumentError
    false
  end

  def enqueue_job(job, ...)
    job.perform_later(...)
  rescue SolidQueue::Job::EnqueueError
    Rails.logger.error("Could not enqueue #{job.name}")
    false
  end

  def ksef_config
    @ksef_config ||= Ksef::Config.new
  end

  def available_profiles
    @available_profiles ||= Profile.all
  end

  def current_user_nip
    session[:ksef_nip]
  end

  def current_profile_name
    session[:ksef_profile_name] || "Guest"
  end

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes
end
