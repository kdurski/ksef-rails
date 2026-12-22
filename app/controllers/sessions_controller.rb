class SessionsController < ApplicationController
  layout :resolve_layout
  before_action :load_profiles, only: [ :new, :create ]
  before_action :load_login_request, only: [ :show, :status, :finalize ]

  def new
  end

  def create
    profile = selected_profile
    unless profile
      flash.now[:alert] = "Select a configured profile to access local invoices."
      render :new, status: :unprocessable_content
      return
    end

    login_request = KsefLoginRequest.create!(
      profile_id: profile.id, profile_name: profile.name, nip: profile.nip, seed_token: profile.token, host: profile.host
    )
    unless enqueue_job(KsefAuthenticateSessionJob, login_request.id)
      login_request.complete_failure!("Could not queue sign-in. Please try again.")
      redirect_to new_session_path, alert: login_request.error_message, status: :see_other
      return
    end

    session[:pending_login_request_id] = login_request.id
    redirect_to session_path(login_request)
  end

  def show
    return if @login_request.pending?

    redirect_to finalize_session_path(@login_request) if @login_request.succeeded?
  end

  def status
    render json: @login_request.status_payload
  end

  def finalize
    if @login_request.failed?
      session.delete(:pending_login_request_id)
      redirect_to new_session_path, alert: "Authentication failed: #{@login_request.error_message}"
      return
    end

    unless @login_request.succeeded?
      redirect_to session_path(@login_request)
      return
    end

    set_authenticated_session!(@login_request)
    @login_request.clear_credentials!
    redirect_to root_path, notice: "Logged in successfully to KSeF"
  end

  def destroy
    # Ideally call Logout API
    reset_session
    redirect_to new_session_path, notice: "Logged out"
  end

  private

  def resolve_layout
    session[:ksef_profile_id].present? && session_valid? ? "application" : "auth"
  end

  def set_authenticated_session!(login_request)
    reset_session

    session[:ksef_session_until] = login_request.access_token_valid_until
    session[:ksef_nip] = login_request.nip
    session[:ksef_host] = login_request.host
    session[:ksef_profile_id] = login_request.profile_id
    session[:ksef_profile_name] = login_request.profile_name
  end

  def load_profiles
    @profiles = available_profiles
  end

  def load_login_request
    @login_request = KsefLoginRequest.find(params[:id])

    return if session[:pending_login_request_id].to_s == @login_request.id.to_s

    redirect_to new_session_path, alert: "Login request expired"
  end

  def selected_profile
    key = params[:profile_id].presence || params[:profile_name].presence
    return nil if key.blank?

    @profiles.find { |profile| profile.id == key } || @profiles.find { |profile| profile.name == key }
  end
end
