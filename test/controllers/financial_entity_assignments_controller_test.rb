require "test_helper"

class FinancialEntityAssignmentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @entity = @user.family.financial_entities.create!(name: "Business", kind: "business")
  end

  test "shows entity management and transaction assignment controls" do
    get financial_entities_path
    assert_response :success
    assert_select "form[action='#{financial_entities_path}']"
    assert_select "select[name=owner_financial_entity_id]"
    assert_select "select[name=financial_entity_id]"

    get transaction_path(entries(:transaction))
    assert_response :success
    assert_select "form[action='#{transaction_financial_entity_path(transactions(:one))}']"
  end

  test "account owner, activity default, and transaction override remain separate" do
    account = accounts(:depository)
    transaction = transactions(:one)
    owner_entity = @user.family.financial_entities.create!(name: "Duncan", kind: "personal")

    patch account_financial_entity_path(account), params: {
      financial_entity_id: @entity.id, owner_financial_entity_id: owner_entity.id
    }
    assert_equal @entity, account.reload.financial_entity
    assert_equal owner_entity, account.owner_financial_entity
    assert_equal @entity, transaction.reload.effective_financial_entity

    other_entity = @user.family.financial_entities.create!(name: "Personal", kind: "personal")
    patch transaction_financial_entity_path(transaction), params: { financial_entity_id: other_entity.id }
    assert_equal other_entity, transaction.reload.effective_financial_entity
    assert transaction.locked?(:financial_entity_id)
    assert_equal @entity, account.reload.financial_entity
    assert_equal owner_entity, account.reload.owner_financial_entity

    patch transaction_financial_entity_path(transaction), params: { financial_entity_id: "" }
    assert_nil transaction.reload.financial_entity_id
    assert transaction.locked?(:financial_entity_id)
    assert_equal @entity, transaction.effective_financial_entity
  end

  test "rejects an entity from another family" do
    other = users(:empty).family.financial_entities.create!(name: "Elsewhere", kind: "personal")

    patch account_financial_entity_path(accounts(:depository)), params: { financial_entity_id: other.id }
    assert_response :not_found
    assert_nil accounts(:depository).reload.financial_entity_id

    patch account_financial_entity_path(accounts(:depository)), params: {
      financial_entity_id: @entity.id, owner_financial_entity_id: other.id
    }
    assert_response :not_found
    assert_nil accounts(:depository).reload.owner_financial_entity_id
  end

  test "backfills unassigned records from an existing entity tag and keeps the tags" do
    tag = @user.family.tags.create!(name: "Entity: BallCraft")
    transaction = transactions(:one)
    transaction.tags << tag
    receipt = @user.family.receipts.create!(user: @user, name: "Workshop invoice",
      file: fixture_file_upload("profile_image.png", "image/png"), tags: [ tag ])

    get financial_entities_path
    assert_select "form[action='#{assign_financial_entities_from_tag_path}']"
    assert_select "select[name=tag_id] option", text: "Entity: BallCraft"

    post assign_financial_entities_from_tag_path, params: { tag_id: tag.id, financial_entity_id: @entity.id }

    assert_redirected_to financial_entities_path
    assert_equal @entity, transaction.reload.financial_entity
    assert transaction.locked?(:financial_entity_id)
    assert_equal @entity, receipt.reload.financial_entity
    assert_includes transaction.tags, tag
    assert_includes receipt.tags, tag
    assert_equal "Assigned 1 transaction and 1 unmatched receipt. Existing tags were kept.", flash[:notice]

    post assign_financial_entities_from_tag_path, params: { tag_id: tag.id, financial_entity_id: @entity.id }
    assert_equal "Assigned 0 transactions and 0 unmatched receipts. Existing tags were kept.", flash[:notice]
    assert_equal @entity, transaction.reload.financial_entity
    assert_equal @entity, receipt.reload.financial_entity
  end

  test "tag backfill overrides account defaults but skips explicit assignments and ambiguous tags" do
    tag = @user.family.tags.create!(name: "Entity: BallCraft")
    another_tag = @user.family.tags.create!(name: "Entity: Duncan")
    existing_entity = @user.family.financial_entities.create!(name: "Personal", kind: "personal")
    account = accounts(:depository)
    account.update!(financial_entity: existing_entity)
    transactions(:one).tags << tag
    explicit_transaction = transactions(:transfer_out)
    explicit_transaction.update!(financial_entity: existing_entity)
    explicit_transaction.tags << tag
    transfer = transactions(:transfer_in)
    transfer.update!(kind: "funds_movement")
    transfer.tags << tag
    ambiguous = @user.family.receipts.create!(user: @user, name: "Ambiguous",
      file: fixture_file_upload("profile_image.png", "image/png"), tags: [ tag, another_tag ])
    already_assigned = @user.family.receipts.create!(user: @user, name: "Assigned",
      financial_entity: existing_entity, file: fixture_file_upload("profile_image.png", "image/png"), tags: [ tag ])

    post assign_financial_entities_from_tag_path, params: { tag_id: tag.id, financial_entity_id: @entity.id }

    assert_redirected_to financial_entities_path
    assert_equal @entity, transactions(:one).reload.financial_entity
    assert_equal existing_entity, account.reload.financial_entity
    assert_nil account.owner_financial_entity_id
    assert_equal existing_entity, explicit_transaction.reload.financial_entity
    assert_nil transfer.reload.financial_entity_id
    assert_nil ambiguous.reload.financial_entity_id
    assert_equal existing_entity, already_assigned.reload.financial_entity
    assert_equal "Assigned 1 transaction and 0 unmatched receipts. Existing tags were kept.", flash[:notice]
  end

  test "tag backfill rejects a tag or entity from another family" do
    tag = @user.family.tags.create!(name: "Entity: BallCraft")
    other_family = users(:empty).family
    foreign_tag = other_family.tags.create!(name: "Entity: Private")
    foreign_entity = other_family.financial_entities.create!(name: "Private", kind: "personal")

    post assign_financial_entities_from_tag_path, params: { tag_id: foreign_tag.id, financial_entity_id: @entity.id }
    assert_response :not_found

    post assign_financial_entities_from_tag_path, params: { tag_id: tag.id, financial_entity_id: foreign_entity.id }
    assert_response :not_found

    post assign_financial_entities_from_tag_path, params: { tag_id: tags(:one).id, financial_entity_id: @entity.id }
    assert_response :not_found
  end

  test "tag backfill cannot change transactions outside the user's account permissions" do
    tag = @user.family.tags.create!(name: "Entity: BallCraft")
    transaction = accounts(:credit_card).entries.create!(name: "Read-only card expense",
      date: Date.current, amount: 25, currency: "USD", entryable: Transaction.new).transaction
    transaction.tags << tag
    sign_in users(:family_member)

    post assign_financial_entities_from_tag_path, params: { tag_id: tag.id, financial_entity_id: @entity.id }

    assert_redirected_to financial_entities_path
    assert_nil transaction.reload.financial_entity_id
    assert_equal "Assigned 0 transactions and 0 unmatched receipts. Existing tags were kept.", flash[:notice]
  end
end
