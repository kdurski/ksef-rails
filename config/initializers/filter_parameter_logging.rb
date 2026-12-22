# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :raw_metadata, /\Axml\z/, :last_sync_error, :request_type, :request_body, :response_body,
  :nip, :seller_name, :buyer_name, :invoice_number, :ksef_number, :net_amount, :gross_amount, :vat_amount
]
