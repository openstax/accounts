namespace :accounts do
  desc 'One-time backfill of Student__c.Initial_Book__c from signup redirects; never overwrites. DRY_RUN=true writes nothing. MAX_UPDATES (default 50000) caps one run; API_FLOOR (default 100000) stops it before the org has fewer daily API requests left'
  # rake accounts:backfill_student_initial_books
  # DRY_RUN=true rake accounts:backfill_student_initial_books
  # MAX_UPDATES=20000 API_FLOOR=120000 rake accounts:backfill_student_initial_books
  task backfill_student_initial_books: :environment do
    dry_run = EnvUtilities.flag('DRY_RUN')
    parse_non_negative_integer = lambda do |name, default|
      raw = ENV[name]
      next default if raw.nil? || raw.strip.empty?

      value = Integer(raw.strip, 10, exception: false)
      abort "#{name} must be a non-negative integer, got #{raw.inspect}. Nothing was done." if value.nil? || value.negative?

      value
    end
    max_updates = parse_non_negative_integer.call('MAX_UPDATES', BackfillStudentInitialBooks::MAX_UPDATES)
    api_floor = parse_non_negative_integer.call('API_FLOOR', BackfillStudentInitialBooks::API_FLOOR)

    stats = BackfillStudentInitialBooks.call(dry_run: dry_run, max_updates: max_updates, api_floor: api_floor)

    puts "#{dry_run ? 'DRY RUN, nothing written. ' : ''}Done:"
    puts "  candidates (linked students with a signup log): #{stats.candidates}"
    puts "  resolvable to a book:                            #{stats.resolvable}"
    puts "  already set or record missing:                   #{stats.already_set_or_missing}"
    puts "  updated:                                         #{stats.updated}"
    puts "  failures:                                        #{stats.failures}"
    puts "  API requests spent by this run:                  #{stats.api_requests_spent}"

    if dry_run
      if stats.api_remaining.nil?
        puts 'Daily API requests: could not read /limits, so headroom is unknown. A real run would refuse to write.'
      else
        headroom = stats.api_remaining - api_floor
        needed = stats.would_write + stats.api_requests_spent
        puts "Daily API requests: #{stats.api_remaining} remaining of #{stats.api_max}; " \
             "floor #{api_floor}; headroom #{headroom}."
        puts "Would write #{stats.would_write} (about #{needed} requests with lookups); cap #{max_updates}."
        fits_headroom = needed <= headroom ? 'yes' : 'NO'
        fits_cap = stats.would_write <= max_updates ? 'yes' : 'NO, a real run stops at the cap'
        puts "Fits under headroom: #{fits_headroom}. Fits under cap: #{fits_cap}."
      end
    else
      reasons = {
        'finished' => 'finished, every resolvable student was handled',
        'max_updates' => "hit MAX_UPDATES (#{max_updates})",
        'api_floor' => "hit the API floor (#{api_floor} remaining requests)",
        'limits_unreadable' => 'could not read /limits from Salesforce, so nothing more was written'
      }
      puts "Stopped because: #{reasons.fetch(stats.stop_reason.to_s)}."
      puts "Daily API requests remaining at last check: #{stats.api_remaining.inspect} of #{stats.api_max.inspect}."
      puts 'Rerunning the same command picks up where this run left off: written students are skipped.'
    end

    if stats.by_book.any?
      names = OpenStax::Salesforce::Remote::Book.all.to_a.to_h { |book| [book.id, book.name] }
      puts dry_run ? 'Would write, by book:' : 'Written, by book:'
      stats.by_book.sort_by { |_, count| -count }.each do |book_id, count|
        puts "  #{names.fetch(book_id, book_id)}: #{count}"
      end
    end
  end
end
