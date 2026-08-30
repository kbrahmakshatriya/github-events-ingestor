# One JSON object per line. No lograge or semantic_logger: for a handful of
# endpoints the gem is not worth the dependency.
class JsonLogFormatter < ::Logger::Formatter
  def call(severity, timestamp, _progname, msg)
    base = { ts: timestamp.utc.iso8601(3), level: severity.to_s.downcase }
    base[:run_id] = Ingestion::Current.run_id if defined?(Ingestion::Current) && Ingestion::Current.run_id
    base[:source_mode] = Ingestion::Current.source_mode if defined?(Ingestion::Current) && Ingestion::Current.source_mode

    payload = msg.is_a?(Hash) ? msg : { message: msg.to_s }
    "#{JSON.generate(base.merge(payload))}\n"
  rescue StandardError => e
    # A logger must never take down its caller.
    %({"level":"error","event":"log.format_failed","error":#{e.message.to_json}}\n)
  end
end
