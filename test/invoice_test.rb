# frozen_string_literal: true

require "test_helper"

class InvoiceTest < Minitest::Test
  def test_builds_the_invoice_link_from_the_payment_id_and_token
    url = Waffo::Pancake::Invoice.url("PAY_6eYCunG3IMmIgcQOnaXdoA", "0123456789abcdef0123456789abcdef")

    assert_equal "https://pancake.waffo.ai/invoice/PAY_6eYCunG3IMmIgcQOnaXdoA?token=0123456789abcdef0123456789abcdef",
                 url
  end

  def test_returns_nil_until_waffo_has_issued_a_token
    assert_nil Waffo::Pancake::Invoice.url("PAY_1", nil)
    assert_nil Waffo::Pancake::Invoice.url("PAY_1", "  ")
  end

  def test_refuses_a_missing_payment_id
    assert_raises(ArgumentError) { Waffo::Pancake::Invoice.url(nil, "tok") }
    assert_raises(ArgumentError) { Waffo::Pancake::Invoice.url("", "tok") }
  end

  def test_encodes_the_token_and_the_path_segment
    url = Waffo::Pancake::Invoice.url("PAY_a/b", "t o&k")

    assert_equal "https://pancake.waffo.ai/invoice/PAY_a%2Fb?token=t%20o%26k", url
  end
end
