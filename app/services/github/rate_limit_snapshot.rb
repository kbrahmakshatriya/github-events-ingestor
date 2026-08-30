module Github
  # Parses x-ratelimit-* headers. Every field is optional and every value is
  # untrusted: missing headers return a null-ish snapshot and garbage values
  # become nil rather than raising. A header parser that can raise would take
  # down ingestion for a reason that has nothing to do with our data.
  class RateLimitSnapshot
    attr_reader :limit, :remaining, :used, :reset_at, :retry_at, :resource, :status

    def initialize(headers: {}, status: nil)
      h = headers.transform_keys { |k| k.to_s.downcase }
      @status    = status
      @limit     = int(h["x-ratelimit-limit"])
      @remaining = int(h["x-ratelimit-remaining"])
      @used      = int(h["x-ratelimit-used"])
      @resource  = h["x-ratelimit-resource"]
      @reset_at  = epoch(h["x-ratelimit-reset"])
      @retry_at  = retry_after(h["retry-after"])
    end

    # GitHub returns 403 OR 429 for rate limiting; there is a known issue about
    # 403 where 429 would be correct. Branch on status + headers, never on the
    # message body string.
    def throttled?
      return true  if retry_at.present?
      return false unless [ 403, 429 ].include?(status)
      remaining.nil? || remaining.zero?
    end

    def present? = [ limit, remaining, used, reset_at ].any?(&:present?)

    private

    def int(v) = v.to_s.match?(/\A-?\d+\z/) ? v.to_i : nil

    def epoch(v)
      i = int(v)
      i && i.positive? ? Time.zone.at(i) : nil
    end

    # GitHub sends Retry-After in seconds; tolerate an HTTP-date too.
    def retry_after(v)
      return nil if v.blank?
      return Time.current + v.to_i.seconds if v.to_s.match?(/\A\d+\z/)
      Time.httpdate(v.to_s) rescue nil
    end
  end
end
