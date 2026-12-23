# frozen_string_literal: true

module Ksef
  class ApiRateLimiter
    # Defaults from the production OpenAPI contract. GET /rate-limits can override them.
    WINDOWS = { "perSecond" => 1.second, "perMinute" => 1.minute, "perHour" => 1.hour }.freeze
    DEFAULTS = {
      "invoiceDownload" => { "perSecond" => 8, "perMinute" => 16, "perHour" => 64 },
      "invoiceMetadata" => { "perSecond" => 8, "perMinute" => 16, "perHour" => 20 },
      "other" => { "perSecond" => 10, "perMinute" => 30, "perHour" => 120 },
      "anonymous" => { "perSecond" => 60 },
      "global" => {}
    }.freeze
    REFRESH_INTERVAL = 15.minutes

    class LimitExceeded < StandardError
      attr_reader :retry_at

      def initialize(retry_at)
        @retry_at = retry_at
        super("KSeF API quota exhausted; retry at #{retry_at}")
      end
    end

    def initialize(host:, nip:, history: false)
      @history = history
      @host = host.to_s
      @nip = nip.to_s.gsub(/\D/, "")
      raise ArgumentError, "host is required" if @host.empty?
      raise ArgumentError, "nip is required" if @nip.empty?
    end

    def refresh!(client)
      last_fetch = KsefApiRateLimit.where(key("invoiceDownload")).pick(:fetched_at)
      return if last_fetch && last_fetch > REFRESH_INTERVAL.ago

      payload = client.get("/rate-limits")
      return unless payload.is_a?(Hash) && !payload["error"]

      rows = DEFAULTS.keys.filter_map do |group|
        caps = payload[group]
        next unless caps.is_a?(Hash)

        valid = caps.slice(*WINDOWS.keys).select { |_, n| n.is_a?(Integer) && (n.positive? || n == -1) }
        key(group).merge(caps: valid, fetched_at: Time.current) if valid.any?
      end
      # Keep any active Retry-After even when the advertised ceilings change.
      KsefApiRateLimit.upsert_all(rows, unique_by: %i[host nip request_type]) if rows.any?
    rescue SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Errno::ECONNREFUSED, Errno::ECONNRESET
      # Discovery is optional. Keep the last known limits or the published defaults.
      Rails.logger.warn("Could not refresh KSeF rate limits")
    end

    def check!(group, now: Time.current)
      retry_at = [ blocked_until(group, now), blocked_until("global", now) ].compact.max
      raise LimitExceeded.new(retry_at) if retry_at && retry_at > now
    end

    def reserve!(request_type)
      group = group_for(request_type)
      with_host_lock do
        KsefApiQuotaEvent.where("occurred_at <= ?", 2.hours.ago).delete_all
        now = Time.current
        check!(group, now:)
        KsefApiQuotaEvent.create!(host: @host, nip: @nip, request_type: group, occurred_at: now)
      end
    end

    def throttle!(request_type, retry_after)
      seconds = Integer(retry_after, exception: false)
      retry_at = (seconds&.positive? ? seconds : 60).seconds.from_now
      attributes = key(group_for(request_type))
      with_host_lock do
        KsefApiRateLimit.insert(attributes, unique_by: %i[host nip request_type])
        record = KsefApiRateLimit.find_by!(attributes)
        record.update!(retry_at:) if record.retry_at.nil? || record.retry_at < retry_at
        retry_at = record.retry_at
      end
      raise LimitExceeded.new(retry_at)
    end

    private

    # Global and anonymous limits span all NIPs on the same host.
    def with_host_lock
      KsefApiQuotaEvent.with_connection do |connection|
        connection.transaction do
          connection.execute("SELECT pg_advisory_xact_lock(hashtext('ksef_quota'), hashtext(#{connection.quote(@host)}))")
          yield
        end
      end
    end

    def key(group)
      KsefApiRateLimit.key_for(@host, @nip, group)
    end

    def group_for(request_type)
      case request_type
      when %r{\AGET /invoices/ksef/} then "invoiceDownload"
      when %r{\APOST /invoices/query/metadata} then "invoiceMetadata"
      when %r{\A(GET|POST) /(auth|security)/} then "anonymous"
      else "other"
      end
    end

    def blocked_until(group, now)
      config = KsefApiRateLimit.find_by(key(group))
      caps = DEFAULTS.fetch(group).merge(config&.caps || {})
      # Leave two metadata requests for the rolling half-hourly sync.
      if @history && group == "invoiceMetadata" && caps["perHour"] > 2
        caps["perHour"] -= 2
      end
      blocked = config&.retry_at
      return blocked if caps.values.none?(&:positive?)

      events = KsefApiQuotaEvent.where(host: @host)
      events = events.where(request_type: group) unless group == "global"
      events = events.where(nip: @nip) unless %w[anonymous global].include?(group)

      # Each rolling window reopens when its Nth newest request ages out.
      recent = events.where("occurred_at > ?", now - 1.hour)
        .order(occurred_at: :desc).limit(caps.values.max).pluck(:occurred_at)
      caps.each do |window, count|
        next if count <= 0 || recent.length < count

        expires = recent[count - 1] + WINDOWS.fetch(window)
        blocked = expires if !blocked || expires > blocked
      end
      blocked
    end
  end
end
