# frozen_string_literal: true

require "test_helper"

class Notifications::RegistryTest < ActiveSupport::TestCase
  test "every kind is registered once, with a label, and every kind class is registered" do
    keys = Notifications::Registry.all.map(&:key)

    assert_equal keys.uniq, keys
    assert(Notifications::Registry.all.all? { |kind| kind.label.present? })
    defined = Notifications::Kind.descendants.select(&:key)
    assert_equal defined.map(&:key).sort, keys.sort
  end

  test "the actionable kinds are the Needs your action category" do
    assert_equal Notifications::Registry.all.select { |kind| kind.category == :needs_action }.map(&:key),
                 Notifications::Registry.actionable_keys
  end

  test "a kind that is not registered is refused" do
    assert_raises(Notifications::Registry::UnknownKind) { Notifications::Registry.fetch("run.exploded") }
    assert_not Notification.new(kind: "run.exploded").valid?
  end
end
