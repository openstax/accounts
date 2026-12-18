require Rails.root.join("lib/ox_posthog")

at_exit { OXPosthog.shutdown }
