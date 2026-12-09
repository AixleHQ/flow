# frozen_string_literal: true

require "test_helper"

class Billing::MarketplaceListingTest < ActiveSupport::TestCase
  LISTING = "https://aws.amazon.com/marketplace/pp/prodview-x"
  CHECKOUT = "https://expresscheckout.marketplace.aws.com/procurement/?productId=prod-x&sellerId=seller-x"

  def configure(saas)
    Settings.stubs(:aws_marketplace).returns(Hashie::Mash.new(saas: saas))
  end

  test "an ended subscription is sent to the listing page, and to the library where none is configured" do
    configure({})
    assert_nil Billing::MarketplaceListing.listing_page_url
    assert_equal Billing::MarketplaceListing::SUBSCRIPTIONS_URL, Billing::MarketplaceListing.listing_url

    configure(listing_url: LISTING)
    assert_equal LISTING, Billing::MarketplaceListing.listing_url
  end

  test "a listing outside Express Checkout names nothing of it" do
    configure(listing_url: LISTING, express_checkout_url: "")

    assert_not Billing::MarketplaceListing.express_checkout?
    assert_nil Billing::MarketplaceListing.express_checkout_url
    assert_nil Billing::MarketplaceListing.express_account_url
    assert_equal({ subscriptions_url: Billing::MarketplaceListing::SUBSCRIPTIONS_URL, express_account_url: nil },
                 Billing::MarketplaceListing.account_links)
  end

  # My Account is one address for every product, so only the checkout link is
  # configured, and it is what says the listing is sold that way.
  test "a listing in Express Checkout names its checkout and the buyer's My Account" do
    configure(express_checkout_url: CHECKOUT)

    assert Billing::MarketplaceListing.express_checkout?
    assert_equal CHECKOUT, Billing::MarketplaceListing.express_checkout_url
    assert_equal Billing::MarketplaceListing::EXPRESS_ACCOUNT_URL, Billing::MarketplaceListing.express_account_url
    assert_equal Billing::MarketplaceListing::EXPRESS_ACCOUNT_URL,
                 Billing::MarketplaceListing.account_links[:express_account_url]
  end

  test "an installation with no Marketplace settings at all still answers" do
    Settings.stubs(:aws_marketplace).returns(nil)

    assert_nil Billing::MarketplaceListing.express_checkout_url
    assert_equal Billing::MarketplaceListing::SUBSCRIPTIONS_URL, Billing::MarketplaceListing.listing_url
  end
end
