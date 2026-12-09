# frozen_string_literal: true

SQLQL::Core::CommandDSL.define(:delete_sake_bottle) do |c|
  c.description "登録済みボトルを完全に削除する（2段階確認必須）"
  c.schema "app"
  c.allowed_roles %w[admin]
  c.requires_confirmation true

  bottle_id = c.arg :bottle_id, :bigint, description: "削除対象のボトルID"

  v_name = c.var :name, :text

  c.select_into v_name, "SELECT name FROM public.sake_bottles WHERE id = #{bottle_id} FOR UPDATE"
  c.guard "#{v_name} IS NOT NULL", error: "指定されたボトルが見つかりません", errcode: "P0004"

  c.delete_from :sake_bottles do |d|
    d.where "id = #{bottle_id}"
  end

  c.returns :jsonb
  c.return_expr "jsonb_build_object('deleted_id', #{bottle_id}, 'name', #{v_name})"
end
