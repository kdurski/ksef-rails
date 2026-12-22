# frozen_string_literal: true

require "test_helper"
class InvoiceFindAllServiceTest < ActiveSupport::TestCase
  class FakeClient
    attr_reader :paths, :bodies

    def initialize(*responses)
      @responses = responses
      @paths = []
      @bodies = []
    end

    def post(path, body)
      raise "Unexpected extra page" if @responses.empty?

      @paths << path
      @bodies << body
      @responses.shift
    end
  end

  def test_call_returns_normalized_invoices
    client = FakeClient.new(
      {
        "invoices" => [
          {
            ksefNumber: "KSEF-1",
            seller: { nip: "1234567890" },
            tags: [ { code: 1 } ]
          }
        ]
      }
    )
    query = { subjectType: "Subject2" }

    result = Ksef::Services::InvoiceFindAllService.new(client: client, query_body: query).call

    assert_equal [ "/invoices/query/metadata?pageSize=100&sortOrder=Asc&pageOffset=0" ], client.paths
    assert_equal [ query ], client.bodies
    assert_equal(
      [
        {
          "ksefNumber" => "KSEF-1",
          "seller" => { "nip" => "1234567890" },
          "tags" => [ { "code" => 1 } ]
        }
      ],
      result
    )
  end

  def test_truncation_resets_the_offset_and_keeps_other_invoices_at_the_same_timestamp
    start = "2026-03-01T00:00:00+01:00"
    cursor = "2026-03-08T14:11:12.123456Z"
    range = { "dateType" => "PermanentStorage", "from" => start, "to" => "2026-03-14T00:00:00+01:00" }
    query = { "subjectType" => "Subject2", "dateRange" => range }
    boundary = { "ksefNumber" => "B", "permanentStorageDate" => cursor }
    client = FakeClient.new(
      { "hasMore" => true, "invoices" => [ { "ksefNumber" => "A" } ] },
      { "hasMore" => true, "isTruncated" => true, "invoices" => [ boundary ] },
      { "hasMore" => true, "invoices" => [ boundary, boundary.merge("ksefNumber" => "C") ] },
      { "hasMore" => false, "invoices" => [ { "ksefNumber" => "D" } ] }
    )

    invoices = Ksef::Services::InvoiceFindAllService.new(client:, query_body: query).call

    assert_equal %w[A B C D], invoices.pluck("ksefNumber")
    assert_equal [ 0, 1, 0, 1 ], client.paths.map { |path| path[/pageOffset=(\d+)/, 1].to_i }
    assert_equal start, range["from"]
    narrowed = query.merge("dateRange" => range.merge("from" => cursor))
    assert_equal [ query, query, narrowed, narrowed ], client.bodies
  end

  def test_later_page_errors_are_reported_instead_of_returning_partial_results
    client = FakeClient.new(
      { "hasMore" => true, "invoices" => [ { "ksefNumber" => "A" } ] },
      { "error" => "Too many requests", "http_status" => 429 }
    )
    service = Ksef::Services::InvoiceFindAllService.new(client:, query_body: {})

    error = assert_raises(Ksef::InvoiceError) { service.call }
    assert_equal 429, error.http_status
  end

  def test_several_pages_can_overlap_when_a_query_restarts_at_an_issue_date
    query = { dateRange: { dateType: "Issue", from: "2026-03-01T00:00:00+01:00" } }.with_indifferent_access
    first = { "hasMore" => true, "invoices" => [ { "ksefNumber" => "A", "issueDate" => "2026-03-03" } ] }
    second = { "hasMore" => true, "invoices" => [ { "ksefNumber" => "B", "issueDate" => "2026-03-03" } ] }
    client = FakeClient.new(
      first, second.merge("isTruncated" => true), first, second,
      { "hasMore" => false, "invoices" => [ { "ksefNumber" => "C", "issueDate" => "2026-03-03" } ] }
    )

    invoices = Ksef::Services::InvoiceFindAllService.new(client:, query_body: query).call

    assert_equal %w[A B C], invoices.pluck("ksefNumber")
    assert_equal "2026-03-03T00:00:00+01:00", client.bodies.last.dig(:dateRange, :from)
    assert_equal "2026-03-01T00:00:00+01:00", query.dig(:dateRange, :from)
  end

  def test_stalled_pages_raise_instead_of_looping
    start = "2026-03-01T00:00:00Z"
    query = { dateRange: { dateType: "PermanentStorage", from: start } }
    repeated = { "hasMore" => true, "invoices" => [ { "ksefNumber" => "A" } ] }
    [
      [ { "hasMore" => true, "invoices" => [] } ],
      [ repeated, repeated ],
      [ repeated.merge("isTruncated" => true) ],
      [ { "isTruncated" => true, "hasMore" => true, "invoices" => [ { "ksefNumber" => "A", "permanentStorageDate" => start } ] } ]
    ].each do |responses|
      client = FakeClient.new(*responses)
      service = Ksef::Services::InvoiceFindAllService.new(client:, query_body: query)
      assert_raises(Ksef::InvoiceError) { service.call }
    end
  end

  def test_call_raises_when_query_body_is_not_hash
    client = FakeClient.new({})
    service = Ksef::Services::InvoiceFindAllService.new(client: client, query_body: "bad")

    assert_raises(Ksef::InvoiceError) { service.call }
  end

  def test_call_raises_when_response_has_error
    client = FakeClient.new({ "error" => "boom", "http_status" => 401 })
    service = Ksef::Services::InvoiceFindAllService.new(client: client, query_body: {})

    error = assert_raises(Ksef::InvoiceError) { service.call }
    assert_match(/boom/, error.message)
    assert_equal 401, error.http_status
  end

  def test_call_raises_on_invalid_invoice_entry
    client = FakeClient.new({ "invoices" => [ "not-a-hash" ] })
    service = Ksef::Services::InvoiceFindAllService.new(client: client, query_body: {})

    assert_raises(Ksef::InvoiceError) { service.call }
  end
end
