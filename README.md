# waffo-pancake

Ruby client for the [Waffo Pancake](https://docs.waffo.ai) merchant API. It signs requests with
your API key, creates checkout sessions, manages subscriptions and products, runs GraphQL
queries, and verifies webhook signatures. It is a Ruby port of the official TypeScript SDK,
[`@waffo/pancake-ts`](https://www.npmjs.com/package/@waffo/pancake-ts), built on the standard
library (`net/http`, `openssl`, `json`) plus the `base64` gem.

## Install

```ruby
gem "waffo-pancake"
```

## Configure

Settings come from `Waffo::Pancake.configure`, which starts from the `WAFFO_*` environment
variables (`WAFFO_MERCHANT_ID`, `WAFFO_PRIVATE_KEY`, `WAFFO_STORE_ID`, `WAFFO_ENVIRONMENT`):

```ruby
Waffo::Pancake.configure do |config|
  config.merchant_id = "MER_..."
  config.private_key = File.read("waffo.pem")
  config.store_id = "STO_..."
  config.environment = "prod"   # which webhook key to trust; nil tries prod, then test
end

Waffo::Pancake.client.cancel_subscription("ORD_...")   # a client built from the configuration
```

Or build a client yourself:

Create an API key in the Dashboard (**API & Development**). A key is bound to test or prod
when it is created, so the key decides the environment.

```ruby
require "waffo/pancake"

client = Waffo::Pancake::Client.new(
  merchant_id: ENV["WAFFO_MERCHANT_ID"],  # MER_...
  private_key: ENV["WAFFO_PRIVATE_KEY"],  # PEM, PEM with literal \n, or bare base64
  logger: Rails.logger                    # optional: one line per request, never the body
)
```

Both arguments default to those environment variables. Keep the private key on the server.

## Checkout

```ruby
# Authenticated checkout (recommended): buyer_identity is your stable id for the customer.
# Waffo uses it for trial eligibility and the customer portal.
session = client.create_authenticated_checkout(
  product_id: "PROD_...",
  currency: "USD",
  buyer_identity: "user-42",
  buyer_email: "ada@example.com",
  success_url: "https://example.com/settings?checkout=success",
  order_merchant_external_id: "user-42",   # comes back on every webhook for the order
  metadata: { "user_id" => "42" }
)
redirect_to session["checkoutUrl"], allow_other_host: true   # ends in #token=...

# Anonymous checkout: the buyer fills everything in on the page.
client.create_checkout_session(product_id: "PROD_...", currency: "USD")
```

Top-level keyword arguments may be snake_case and are sent as camelCase. Nested hashes
(`metadata`, `prices`, `billing_detail`'s fields) are sent exactly as given.

## Customer portal

A customer who is signed in on your site can enter the store's customer portal without an email
code. Use the `buyer_identity` you gave at authenticated checkout, taken from your own session.

```ruby
link = client.create_customer_portal_link(buyer_identity: current_user.id)  # store_id: defaults to WAFFO_STORE_ID
# => {"portalUrl" => "https://pancake.waffo.ai/consumer/portal/store/STO_...#token=...", "expiresAt" => "..."}
```

The URL is a bearer credential: make a new one on each click, answer with a 302 and
`Cache-Control: no-store` / `Referrer-Policy: no-referrer`, and never log, cache or email it.
The portal opens on the API key's environment. In Rails, the concern does all of that:

```ruby
class WaffoPortalController < ApplicationController
  include Waffo::Pancake::CustomerPortalController
  before_action :authenticate_user!

  def show
    redirect_to_waffo_customer_portal(buyer_identity: current_user.id)  # 502 if Waffo fails
  end
end
```

Link to that route with a plain `<a>`, so nothing prefetches it. Set a Website in the store
settings: the portal's return button links only there.

## Subscriptions

```ruby
client.cancel_subscription("ORD_...")      # => {"orderId" => "ORD_...", "status" => "canceling"}
client.subscription_order("ORD_...")       # GraphQL; nil when unknown
# => {"status" => "active", "currentPeriodEnd" => "2027-10-08T...", "merchantProvidedBuyerIdentity" => "user-42", ...}
```

`canceling` keeps access until `currentPeriodEnd`. The terminal `canceled` arrives as a webhook.

Waffo's gateway refuses an API key on `reactivate_subscription` and `cancel_onetime_order` with
a 401. Call them as the customer; see [Customer sessions](#customer-sessions).

## Products

```ruby
client.create_subscription_product(
  store_id: "STO_...", name: "Pro", billing_period: "yearly",
  prices: { "USD" => { amount: "9.99", taxCategory: "saas" } }
)
client.publish_subscription_product(id: "PROD_...")  # test → prod, first publish only
```

Amounts are display strings (`"9.99"`), not cents.

## Stores, coupons and refunds

```ruby
client.create_store(name: "My Store")
client.update_store(id: "STO_...", logo: Waffo::Pancake::NULL)   # NULL clears a field; nil is dropped

client.update_onetime_product_status(id: "PROD_...", status: "inactive")
client.create_subscription_product_group(store_id: "STO_...", name: "Plans", product_ids: ["PROD_..."])

client.update_webhook(id: webhook["id"], url: "https://example.com/hooks/waffo")
client.add_notification_recipient(store_id: "STO_...", email: "ops@example.com")
client.add_store_merchant(store_id: "STO_...", email: "ada@example.com", role: "member")

coupon = client.create_coupon(store_id: "STO_...", name: "Launch", discount: { type: "percentage", percentOff: 20 })
client.generate_promotion_codes(coupon_id: "CPN_...", count: 100, prefix: "LAUNCH")

client.create_refund_ticket(payment_id: "PAY_...", reason: "Duplicate charge",
                            requested_amount: { amount: "9.99", currency: "USD" })
client.scan_prompt(prompt: "...")
```

Every action takes `idempotency_key:` (1 to 256 characters of `A-Z a-z 0-9 _ -`). It is sent as
`X-Idempotency-Key`, and Waffo keeps the answer for 24 hours. Nothing is sent unless you pass one,
and Waffo does not deduplicate a write without a key: a write retried after a timeout can run twice.
Pass a key on every write that a retry could repeat. Use a key that is unique per request; a key
built from a hash of the body, or a short guessable one, can collide with another request's key.

```ruby
client.create_refund_ticket(..., idempotency_key: "refund-#{order.id}")
```

When Waffo sends warnings with a successful answer, the result has a `"warnings"` key.

## Customer sessions

Some routes act as one customer and take a session token instead of an API key. A token does not
carry an environment, so the session needs one, from `environment:` or the configuration.

```ruby
token = client.issue_session_token(buyer_identity: "user-42", store_id: "STO_...")["token"]
customer = client.customer(token, environment: "test")

customer.reactivate_subscription("ORD_...")
customer.cancel_onetime_order("ORD_...")
customer.create_onetime_order(checkout_session_id: "cs_...", billing_detail: { country: "US", ... },
                              language: "en", buyer_email: "ada@example.com")
# create_subscription_order takes the same arguments. buyer_email: is required unless the checkout
# session already has one.
customer.graphql("{ onetimeOrders { id status } }")
```

`inspect` hides the token. A plan change the customer confirms on Waffo's page:

```ruby
link = client.create_authenticated_plan_change(origin_order_id: "ORD_...", product_id: "PROD_...",
                                               currency: "USD", buyer_identity: "user-42")
redirect_to link["checkoutUrl"], allow_other_host: true   # a bearer credential: never log it
```

Anonymous checkout with only the public store slug, which needs no secret:

```ruby
storefront = Waffo::Pancake::StoreCheckout.new(store_slug: "my-store", environment: "test")
storefront.create_checkout_session(product_id: "PROD_...", currency: "USD")
```

## Reading data

```ruby
client.onetime_products(limit: 20)                     # store_id: defaults to WAFFO_STORE_ID
client.onetime_products(store_slug: "my-store")
client.onetime_products_count
client.onetime_product("PROD_...")                     # nil when unknown
client.payments(filter: { status: { eq: "succeeded" } }, order_by: :created_at_desc, offset: 20)
client.promotion_codes(coupon_id: "CPN_...")
client.subscription_product_versions("PROD_...")
client.me
```

There are readers for stores, merchants, store merchants, products, product groups, orders,
payments, refunds, refund tickets, chargebacks, customers, coupons, promotion codes, discount
applications, email deliveries, cancel reasons, webhooks and notification recipients.
`Waffo::Pancake::API::Queries::LISTS` is the full table. `fields:` replaces the default selection.
It is written into the query, so it must come from your code and never from a request. Filters
travel as GraphQL variables, so they are safe for any value.

Analytics return the fields you ask for, and aggregates can group by a dimension:

```ruby
client.order_statistics(fields: "totalCount buyerMetrics { totalBuyers }",
                        start_date: 1.month.ago, end_date: Time.now, currency: "USD")
client.payments_aggregate(group_by: :status, granularity: :month, filter: { currency: { eq: "USD" } })
```

Anything else goes through the low-level calls:

```ruby
client.graphql("query ($id: String!) { payoutTicket(id: $id) { id status } }", id: "...")
client.action("/v1/actions/some-group/some-action", { some_param: "..." })
```

## Invoices

Waffo gives every succeeded payment an `invoiceToken`, read with the payment's GraphQL fields.
`Invoice.url` builds the buyer's invoice link from the payment id and that token. It returns nil
while the token is missing, which is before the payment succeeds:

```ruby
Waffo::Pancake::Invoice.url("PAY_...", invoice_token)
# => "https://pancake.waffo.ai/invoice/PAY_...?token=..."
```

The link is a bearer credential for that one invoice: it grants nothing else, and the receipt email
contains the same link. `payments` selects `invoiceToken` by default.

## Webhooks

Pass the raw body; a body that was parsed and re-serialized will not verify.

```ruby
class WaffoWebhooksController < ActionController::Base
  skip_forgery_protection

  def create
    event = Waffo::Pancake::Webhook.verify(
      request.raw_post,
      request.headers["X-Waffo-Signature"],
      environment: "prod"            # or "test"; omit to try prod, then test
    )
    # Deduplicate on event.id: a retry redelivers the same id.
    case event.event_type
    when "order.completed" then                                 # record event.data.charged_amount
    when "subscription.activated", "subscription.renewed" then # grant access until data["currentPeriodEnd"]
    when "subscription.canceled" then                           # revoke access
    end
    head :ok
  rescue Waffo::Pancake::InvalidSignature
    head :unauthorized
  end
end
```

The platform's public keys are built in. When Waffo rotates them, set
`WAFFO_WEBHOOK_PROD_PUBLIC_KEY` / `WAFFO_WEBHOOK_TEST_PUBLIC_KEY` (or `WAFFO_WEBHOOK_PUBLIC_KEY` for
both), or pass `public_key:`. Timestamps may be up to 45 minutes old and 1 minute ahead by default
(`tolerance:`, `future_tolerance:`, in seconds; `tolerance: 0` turns the check off).

`Waffo::Pancake::Webhook::EVENT_TYPES` lists the 16 event types: payment, subscription, refund and
store. `Webhook.family` names each one's family (`:payment`, `:refund`, `:subscription`, `:store`), and
`event.store?` answers for the store family.

`store.domain_changed` and `store.domain_unbound` carry the store's domain. A store that leaves
production with `store.domain_unbound` gets it from production webhooks only; its `id` and `eventId`
are plain UUIDs, not `PAY_xxx` style ids.

### Payment, refund and store fields

| Reader | Field | Events |
|---|---|---|
| `payment_timestamp` | `paymentTimestamp` | Payment, `refund.*`: UTC with milliseconds, e.g. `2026-03-10T08:29:58.412Z` |
| `payment_method`, `payment_method_brand` | `paymentMethod`, `paymentMethodBrand` | Same, when known. The brand is an open string (`wechatpay`, `alipay`, `visa`, ...) |
| `payment_id`, `payment_status`, `payment_date`, `payment_last4`, `payment_failure_reason` | `paymentId`, `paymentStatus`, `paymentDate`, `paymentLast4`, `paymentFailureReason` | Payment and `refund.*` events |
| `refund_status`, `refund_reason`, `refund_created_at` | `refundStatus`, `refundReason`, `refundCreatedAt` | `refund.*` |
| `plan_change` | `planChange` | `subscription.plan_changed`, `plan_change_scheduled`, `plan_change_failed` |
| `store_id`, `store_name`, `old_domain`, `new_domain`, `effective_at` | `storeId`, `storeName`, `oldDomain`, `newDomain`, `effectiveAt` | `store.domain_changed`; `old_domain` is nil when the store had no verified domain |
| `domain`, `unbound_at`, `unbind_method` | `domain`, `unboundAt`, `method` | `store.domain_unbound`; `unbind_method` is `"merchant"` or `"admin"` |

A deprecated field read on an event that does not carry it (for example `amount` on a store event)
reports the warning without raising.

### Amount fields

`verify` returns a `Waffo::Pancake::Webhook::Event`, a Hash with readers. Its `data` reads
the amount fields by what they describe:

| Reader | Field | Events |
|---|---|---|
| `charged_amount` | `chargedAmount` | Payment (`order.completed`, `subscription.payment_succeeded`): what the buyer was actually charged, after prorated credits, trials and zero-amount card checks |
| `list_price` | `listPrice` | Payment: the list price behind the charge (`total`, `subtotal`, `taxAmount`, `taxRate`, `taxName`) |
| `refunded_amount` | `refundedAmount` | `refund.*`: what this refund returned |
| `original_charged_amount` | `originalChargedAmount` | `refund.*`: what the refunded payment actually collected, the most a refund can reach |
| `original_payment` | `originalPayment` | `refund.*`: the refunded payment's list price |
| `plan_price` | `planPrice` | Other `subscription.*` events: the plan's price for the current period |
| `period_number`, `first_period?`, `renewal?` | `periodNumber` | Subscription events, `subscription.payment_succeeded` and subscription refunds: 1 for the first period, N for the Nth renewal |

`chargedAmount`, `refundedAmount` and `originalChargedAmount` are absent (nil) when the payment
channel reported no amount. `periodNumber` counts failed charges too, is `0` before a scheduled
plan change takes effect, and is not a deduplication key.

`amount`, `total`, `subtotal`, `taxAmount`, `taxRate` and `taxName` are deprecated: one name meant
a different amount per event family. Waffo sends them until its next major API version, not
before 2027-09-20. Since 2026-09-21, `amount` on payment events is the charged amount, so a check
such as `amount == total` fails there. Reading one of them with `[]`, `fetch` or `dig` still
returns the value, and reports the field to read instead for that event type:

```
DEPRECATION WARNING: Waffo webhook data["amount"] is deprecated on refund.succeeded; read data["refundedAmount"] instead. ...
```

Outside Rails each message is printed once per process with `Kernel#warn`. In Rails it goes to
`Rails.application.deprecators[:waffo_pancake]`, so `config.active_support.deprecation` applies
(`:raise` in tests finds every place to change). Set `config.deprecator` to any object answering
`warn(message, callstack)`, or to nil to turn the warnings off. A stored payload (or one that went
through a job) is a plain Hash again: `Waffo::Pancake::Webhook::Event.wrap(payload)` brings the
readers and warnings back.

### Delivery records

```ruby
client.webhook_deliveries(status: :failed, limit: 20)  # store_id: defaults to WAFFO_STORE_ID
# => [{"id" => ..., "eventType" => ..., "status" => "failed", "httpStatus" => 500, "attemptCount" => 4,
#      "payload" => ..., "responseBody" => ..., "lastAttemptedAt" => ..., ...}]
client.webhook_deliveries_count(status: :failed)
client.webhook_deliveries(event_type: "refund.succeeded", filter: { createdAt: { gte: 1.week.ago } }, offset: 20)
```

Waffo retries a delivery 3 times and has no manual redelivery. To process a failed one again,
run your own handler on its payload:

```ruby
client.webhook_deliveries(status: :failed).each do |delivery|
  HandleWaffoEventJob.perform_later(Waffo::Pancake::Webhook::Event.wrap(delivery["payload"]))
end
```

## Rails

Inside a Rails app the gem configures itself. Settings are read in this order, the last one
winning: `WAFFO_*` environment variables, `credentials.waffo`, `config.waffo_pancake`, then
`Waffo::Pancake.configure` in an initializer. The logger is `Rails.logger`, `private_key`
is added to `filter_parameters`, and redirects to a URL with `#token=` (authenticated checkout,
customer portal) to `filter_redirect`.

```yaml
# bin/rails credentials:edit
waffo:
  merchant_id: MER_...
  private_key: "-----BEGIN PRIVATE KEY-----\n..."
  store_id: STO_...
  environment: prod
```

```sh
bin/rails generate waffo_pancake:install          # add --skip-events-table to leave out the table
bin/rails db:migrate
```

The generator adds `config/initializers/waffo_pancake.rb`, a `POST /webhooks/waffo` route, and
`WaffoWebhooksController`. Unless `--skip-events-table` is given it also adds a
`waffo_webhook_events` table (one row per delivery id, so a retry is not handled twice), its
model and a `WaffoWebhookJob` to fill in.

The controller uses the `Waffo::Pancake::WebhookController` concern, which you can also include
in your own controller:

```ruby
class WaffoWebhooksController < ActionController::Base
  include Waffo::Pancake::WebhookController

  def create
    HandleWaffoEventJob.perform_later(waffo_event)   # verified Webhook::Event; wrap it again in the job
    head :ok
  end
end
```

Before the action the concern:

- verifies `X-Waffo-Signature` with the configured key, and answers 401 if it fails;
- answers 413 for a body over 256 KB;
- answers 200 without running the action when the delivery is for another `environment` or `store_id` (when those are configured), since an error status only makes Waffo retry it;
- keeps the payload out of `params` and the request log.

### Instrumentation

With ActiveSupport loaded (or any object answering `instrument(name, payload) { }` set as
`config.instrumenter`), the gem reports:

| Event | Payload |
|---|---|
| `request.waffo_pancake` | `method`, `path`, `status` (nil when there was no answer), `exception` when raised |
| `verify_webhook.waffo_pancake` | `environment`, `event_id`, `event_type`, `mode`, `exception` when refused |

```ruby
ActiveSupport::Notifications.subscribe("request.waffo_pancake") do |event|
  Rails.logger.info("Waffo #{event.payload[:path]} #{event.payload[:status]} #{event.duration.round}ms")
end
```

### Testing

```ruby
# spec/rails_helper.rb (or test/test_helper.rb with ActiveSupport::TestCase)
require "waffo/pancake/test_helpers"
RSpec.configure { |config| config.include Waffo::Pancake::TestHelpers }

it "accepts a signed delivery" do
  body = waffo_webhook_event("subscription.activated", data: { "orderId" => "ORD_1" }).to_json
  with_waffo_webhook_key { post "/webhooks/waffo", params: body, headers: waffo_webhook_headers(body) }
  expect(response).to have_http_status(:ok)
end

it "cancels at Waffo" do
  with_fake_waffo_client(Waffo::Pancake::TestHelpers::FakeClient.new("ORD_1" => { "status" => "active" })) do |waffo|
    post "/billing/cancel"
    expect(waffo.calls).to include([:cancel_subscription, "ORD_1"])
  end
end
```

`FakeClient` answers `subscription_order` from the orders it was given, moves an order to
`canceling` / `active` on cancel / reactivate, records every call in `calls`, and raises
`fail_with` when set. It has every API method: lists answer `[]`, counts `0`, reads `nil` and
writes `{}`. `customer(token)` answers with the same fake.

## Errors

| Class | When |
|---|---|
| `Waffo::Pancake::Rejected` | Waffo refused the request (4xx other than 429). `status` and `errors` carry the details. |
| `Waffo::Pancake::Unavailable` | Network failure, timeout, 429 or 5xx. Worth retrying later, after `retry_after` seconds when it is set. |
| `Waffo::Pancake::ConfigurationError` | Missing merchant id, or a key that does not parse. |
| `Waffo::Pancake::InvalidSignature` | A webhook that does not verify. |

All inherit from `Waffo::Pancake::Error`.

## Testing your code

`Client.new` takes a `transport:` callable that replaces the HTTP call. It receives the URI,
the headers and the JSON body and returns `[status, body]` or `[status, body, headers]`.

```ruby
transport = ->(uri, headers, json) { [200, '{"data":{"orderId":"ORD_1","status":"canceling"}}'] }
client = Waffo::Pancake::Client.new(merchant_id: "MER_x", private_key: key, transport: transport)
```

Test cards: `4576 7500 0000 0110` succeeds and `4576 7500 0000 0220` is declined.

## Development

```sh
bundle install
bundle exec rake test        # test:core (no Rails loaded) and test:rails
```

`rake test:live` calls the real API. It needs a **test-mode** key and refuses to run otherwise:

```sh
WAFFO_LIVE=1 WAFFO_ENVIRONMENT=test WAFFO_MERCHANT_ID=... WAFFO_PRIVATE_KEY=... WAFFO_STORE_ID=... \
  bundle exec rake test:live
```

`WAFFO_STORE_ID` is only read. Writes go to a temporary store that the run creates and deletes.
The `Live API` workflow runs this on pushes to `main` and by hand, from the `WAFFO_*` Actions
secrets. It never runs for pull requests, so a fork cannot reach the key.

Releases are published to RubyGems by the `Release` workflow when a `v*` tag is pushed (see
[RELEASING.md](RELEASING.md)). It uses
[trusted publishing](https://guides.rubygems.org/trusted-publishing/), so no API key is stored.

## License

MIT
