# frozen_string_literal: true

require "erb"

module Waffo
  module Pancake
    # The buyer-facing invoice page of one payment. Waffo gives a succeeded payment an
    # `invoiceToken` (GraphQL `payment(id:) { invoiceToken }`); the page needs both values.
    # The token is a bearer credential for that one invoice and grants nothing else.
    module Invoice
      BASE_URL = "https://pancake.waffo.ai/invoice"

      module_function

      # Returns nil until the payment succeeds, because Waffo issues the token then.
      #
      #   Invoice.url("PAY_...", payment["invoiceToken"])
      #   # => "https://pancake.waffo.ai/invoice/PAY_...?token=..."
      def url(payment_id, invoice_token)
        raise ArgumentError, "payment_id is required" if payment_id.to_s.strip.empty?
        return nil if invoice_token.to_s.strip.empty?

        "#{BASE_URL}/#{ERB::Util.url_encode(payment_id)}?token=#{ERB::Util.url_encode(invoice_token)}"
      end
    end
  end
end
