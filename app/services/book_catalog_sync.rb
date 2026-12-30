# Upserts a Book row for every book the CMS lists, so saved books and the books page keep
# working when the CMS is slow.
class BookCatalogSync
  def self.call(entries = nil)
    new(entries || BookCatalog.new.available_books).call
  end

  def initialize(entries, logger: Rails.logger)
    @entries = entries
    @logger = logger
  end

  def call
    @entries.each do |attrs|
      Book.find_or_create_from_catalog!(attrs)
    rescue StandardError => e
      @logger.error("[BookCatalogSync] Failed to sync book #{attrs[:book_uuid]}: #{e.message}")
    end
  end
end
