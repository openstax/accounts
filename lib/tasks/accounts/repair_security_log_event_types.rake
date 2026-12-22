namespace :accounts do
  desc 'One-time repair: renumber production security logs written before 2022-02-23 ' \
       'under older event_type numberings'
  # DRY_RUN=true rake accounts:repair_security_log_event_types
  # rake accounts:repair_security_log_event_types
  # UNDO=true rake accounts:repair_security_log_event_types   (UNDO=true DRY_RUN=true previews)
  task repair_security_log_event_types: :environment do
    dry_run = EnvUtilities.flag('DRY_RUN')
    undo = EnvUtilities.flag('UNDO')
    names = SecurityLog.event_types.invert

    results = RepairSecurityLogEventTypes.call(dry_run: dry_run, undo: undo)

    results.each do |label, result|
      case result
      when Hash
        $stdout.puts("#{label}: #{result.values.sum} rows")
        result.each do |change, count|
          old, new = change.split(' -> ').map(&:to_i)
          $stdout.puts("  #{old} -> #{new}  #{names[old]} -> #{names[new]}  #{count}")
        end
      when Integer
        $stdout.puts("#{label}: #{result} rows changed")
      else
        $stdout.puts("#{label}: #{result}, skipped")
      end
    end
    $stdout.puts(dry_run ? 'DRY RUN -- no rows changed.' : 'Done.')
  end
end
