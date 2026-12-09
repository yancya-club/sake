# frozen_string_literal: true

require "sqlql"

module SakeCellar
  module Schema
    LABEL_POLICY = SQLQL::Core::LabelPolicy.new(
      roles: {
        anonymous: :public,
        admin: :pii
      }
    )

    def self.build
      SQLQL::Core::Schema.new(
        tables: [
          SQLQL::Core::TableConfig.new(
            name: :sake_bottles,
            description: "地下セラーに保存している日本酒ボトル一覧",
            columns: [
              SQLQL::Core::ColumnSpec.new(name: :id, label: :public, type: "bigint", description: "ボトルID"),
              SQLQL::Core::ColumnSpec.new(name: :slug, label: :public, type: "text", description: "URLスラッグ"),
              SQLQL::Core::ColumnSpec.new(name: :name, label: :public, type: "text", description: "銘柄名"),
              SQLQL::Core::ColumnSpec.new(name: :kana, label: :public, type: "text", description: "ふりがな"),
              SQLQL::Core::ColumnSpec.new(name: :brewery, label: :public, type: "text", description: "蔵元"),
              SQLQL::Core::ColumnSpec.new(name: :prefecture, label: :public, type: "text", description: "都道府県"),
              SQLQL::Core::ColumnSpec.new(name: :municipality, label: :public, type: "text", description: "市区町村"),
              SQLQL::Core::ColumnSpec.new(name: :category, label: :public, type: "text", description: "特定名称・種別"),
              SQLQL::Core::ColumnSpec.new(name: :brew_year, label: :public, type: "text", description: "醸造年度 (BY)"),
              SQLQL::Core::ColumnSpec.new(name: :rice, label: :public, type: "text", description: "原料米"),
              SQLQL::Core::ColumnSpec.new(name: :polishing_ratio, label: :public, type: "integer", description: "精米歩合 (%)"),
              SQLQL::Core::ColumnSpec.new(name: :abv, label: :public, type: "numeric", description: "アルコール度数 (%)"),
              SQLQL::Core::ColumnSpec.new(name: :smv, label: :public, type: "numeric", description: "日本酒度"),
              SQLQL::Core::ColumnSpec.new(name: :acidity, label: :public, type: "numeric", description: "酸度"),
              SQLQL::Core::ColumnSpec.new(name: :amino_acidity, label: :public, type: "numeric", description: "アミノ酸度"),
              SQLQL::Core::ColumnSpec.new(name: :yeast, label: :public, type: "text", description: "使用酵母"),
              SQLQL::Core::ColumnSpec.new(name: :volume_ml, label: :public, type: "integer", description: "容量 (ml)"),
              SQLQL::Core::ColumnSpec.new(name: :bottled_ym, label: :public, type: "text", description: "製造・出荷年月 (YYYY-MM)"),
              SQLQL::Core::ColumnSpec.new(name: :status, label: :public, type: "text", description: "状態 (sealed / opened / empty)"),
              SQLQL::Core::ColumnSpec.new(name: :quantity, label: :public, type: "integer", description: "本数"),
              SQLQL::Core::ColumnSpec.new(name: :remaining_pct, label: :public, type: "integer", description: "残量 (%)"),
              SQLQL::Core::ColumnSpec.new(name: :location, label: :public, type: "text", description: "保管場所"),
              SQLQL::Core::ColumnSpec.new(name: :serving_temp, label: :public, type: "text", description: "おすすめの飲み方"),
              SQLQL::Core::ColumnSpec.new(name: :front_image_path, label: :public, type: "text", description: "表ラベル画像パス"),
              SQLQL::Core::ColumnSpec.new(name: :back_image_path, label: :public, type: "text", description: "裏ラベル画像パス"),
              SQLQL::Core::ColumnSpec.new(name: :label_notes, label: :public, type: "text", description: "ラベル記載の特徴"),
              SQLQL::Core::ColumnSpec.new(name: :tasting_notes, label: :public, type: "text", description: "公開テイスティングメモ"),
              SQLQL::Core::ColumnSpec.new(name: :private_notes, label: :confidential, type: "text", description: "管理者専用メモ（購入店・入手経路等）"),
              SQLQL::Core::ColumnSpec.new(name: :purchase_price_jpy, label: :confidential, type: "integer", description: "購入価格（円・管理者専用）"),
              SQLQL::Core::ColumnSpec.new(name: :acquired_on, label: :public, type: "date", description: "入手日"),
              SQLQL::Core::ColumnSpec.new(name: :opened_on, label: :public, type: "date", description: "開栓日"),
              SQLQL::Core::ColumnSpec.new(name: :finished_on, label: :public, type: "date", description: "飲み切り日"),
              SQLQL::Core::ColumnSpec.new(name: :created_at, label: :public, type: "timestamptz", description: "登録日時"),
              SQLQL::Core::ColumnSpec.new(name: :updated_at, label: :public, type: "timestamptz", description: "更新日時")
            ]
          ),
          SQLQL::Core::TableConfig.new(
            name: :tasting_logs,
            description: "開栓・テイスティング・飲み切りの履歴ログ",
            columns: [
              SQLQL::Core::ColumnSpec.new(name: :id, label: :public, type: "bigint", description: "ログID"),
              SQLQL::Core::ColumnSpec.new(name: :bottle_id, label: :public, type: "bigint", description: "ボトルID"),
              SQLQL::Core::ColumnSpec.new(name: :event_type, label: :public, type: "text", description: "種別 (acquired / opened / tasted / finished / note)"),
              SQLQL::Core::ColumnSpec.new(name: :temperature, label: :public, type: "text", description: "飲用温度"),
              SQLQL::Core::ColumnSpec.new(name: :rating, label: :public, type: "smallint", description: "評価 (1〜5)"),
              SQLQL::Core::ColumnSpec.new(name: :comment, label: :public, type: "text", description: "コメント"),
              SQLQL::Core::ColumnSpec.new(name: :logged_on, label: :public, type: "date", description: "記録日"),
              SQLQL::Core::ColumnSpec.new(name: :created_at, label: :public, type: "timestamptz", description: "登録日時")
            ]
          )
        ],
        virtual_ctes: [
          SQLQL::Core::VirtualCTE.new(
            name: :cellar_summary,
            description: "地下セラーの在庫集計サマリ",
            columns: %w[
              total_bottles
              in_stock_count
              sealed_count
              opened_count
              empty_count
              total_volume_ml
              estimated_remaining_ml
              brewery_count
              prefecture_count
            ],
            builder: lambda do |_ctx, _q|
              <<~SQL.strip
                SELECT
                  COUNT(*)::integer AS total_bottles,
                  COALESCE(SUM(CASE WHEN status <> 'empty' THEN quantity ELSE 0 END), 0)::integer AS in_stock_count,
                  COUNT(*) FILTER (WHERE status = 'sealed')::integer AS sealed_count,
                  COUNT(*) FILTER (WHERE status = 'opened')::integer AS opened_count,
                  COUNT(*) FILTER (WHERE status = 'empty')::integer AS empty_count,
                  COALESCE(SUM(CASE WHEN status <> 'empty' THEN volume_ml * quantity ELSE 0 END), 0)::integer AS total_volume_ml,
                  COALESCE(SUM(CASE WHEN status <> 'empty' THEN (volume_ml * GREATEST(quantity, 1) * remaining_pct) / 100 ELSE 0 END), 0)::integer AS estimated_remaining_ml,
                  COUNT(DISTINCT brewery)::integer AS brewery_count,
                  COUNT(DISTINCT prefecture)::integer AS prefecture_count
                FROM public.sake_bottles
              SQL
            end
          )
        ],
        label_policy: LABEL_POLICY
      )
    end

    def self.load_commands(commands_dir:)
      compiled = Dir.glob(File.join(commands_dir, "*.rb")).sort.filter_map do |path|
        res = eval(File.read(path), TOPLEVEL_BINDING, path) # rubocop:disable Security/Eval
        res.is_a?(SQLQL::Core::CommandDSL::CompiledCommand) ? res : nil
      end

      SQLQL::Core::CommandRegistry.new(
        commands: compiled.map(&:to_command_spec)
      )
    end
  end
end
