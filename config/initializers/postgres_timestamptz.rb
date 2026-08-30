# Rails' PG adapter defaults to `timestamp without time zone`. This service
# reasons about reset windows and TTLs across container timezones -- store the zone.
ActiveSupport.on_load(:active_record_postgresqladapter) do
  self.datetime_type = :timestamptz
end
