# frozen_string_literal: true

require "test_helper"

class Boards::KeyTest < ActiveSupport::TestCase
  test "a name gives its first three letters or digits, a digit while the key is taken" do
    vectors = {
      [ "Design", [] ] => "DES", [ "Dev", [] ] => "DEV", [ "QA", [] ] => "QA", [ "Default", [] ] => "DEF",
      [ "Ops & Support", [] ] => "OPS", [ "Ops 2", [] ] => "OPS", [ "Q", [] ] => nil, [ "Дизайн", [] ] => nil,
      [ "Map", [] ] => "MAP2", [ "QA", [ "QA" ] ] => "QA2"
    }

    vectors.each do |(name, taken), key|
      derived = Boards::Key.derive(name, taken: taken)
      key ? assert_equal(key, derived, name) : assert_nil(derived, name)
    end
  end

  test "a key is checked for form, the reserved word and the project's other boards" do
    project = create(:project, :standalone)
    dev = create(:board, project: project, name: "Dev", key: "DEV")

    assert_equal "QA", Boards::Key.validate!(" qa ", project: project)
    assert_equal "DEV", Boards::Key.validate!("dev", project: project, board: dev)
    assert_equal "DEV is already used by Dev.", assert_raises(Boards::KeyTaken) { Boards::Key.validate!("dev", project: project) }.message
    assert_equal "Use 2–5 letters or digits.", assert_raises(Boards::KeyMalformed) { Boards::Key.validate!("D-1", project: project) }.message
    assert_equal "MAP is reserved.", assert_raises(Boards::KeyReserved) { Boards::Key.validate!("map", project: project) }.message
  end

  test "a board made without a key takes one from its name" do
    project = create(:project, :standalone)
    create(:board, project: project, name: "QA", key: "QA")

    assert_equal "QA2", Board.create!(project: project, name: "Q&A").key
  end
end
