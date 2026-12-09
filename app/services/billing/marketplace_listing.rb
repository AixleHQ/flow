# frozen_string_literal: true

module Billing
  # Where a buyer is sent to act on the subscription in AWS. Two places, for
  # two states: the subscription library manages one that is running, and the
  # listing's own page is where a new one is taken out -- the library shows an
  # ended subscription and offers nothing to do about it.
  #
  # A buyer who came through AWS Marketplace Express Checkout has neither: they
  # have no AWS console, and manage everything in that catalogue's My Account.
  # AWS marks no subscription as bought that way, so nothing here can choose
  # between the two for one buyer. Where the listing is in Express Checkout,
  # callers offer both.
  module MarketplaceListing
    SUBSCRIPTIONS_URL = "https://aws.amazon.com/marketplace/library"
    INVOICES_URL = "https://console.aws.amazon.com/billing/home#/bills"
    EXPRESS_ACCOUNT_URL = "https://expresscheckout.marketplace.aws.com/subscriptions"

    def self.subscriptions_url = SUBSCRIPTIONS_URL

    def self.invoices_url = INVOICES_URL

    def self.listing_url
      listing_page_url || SUBSCRIPTIONS_URL
    end

    # The listing's page, or nil where none is configured: an offer to pay
    # through AWS Marketplace cannot fall back to the library.
    def self.listing_page_url
      ::Settings.aws_marketplace&.saas&.listing_url.presence
    end

    def self.express_checkout_url
      ::Settings.aws_marketplace&.saas&.express_checkout_url.presence
    end

    # Subscriptions, the card and invoices for an Express Checkout buyer. The
    # address is the same for every product; nil where the listing is not sold
    # that way.
    def self.express_account_url
      EXPRESS_ACCOUNT_URL if express_checkout_url
    end

    def self.express_checkout? = express_checkout_url.present?

    def self.account_links
      { subscriptions_url: subscriptions_url, express_account_url: express_account_url }
    end
  end
end
