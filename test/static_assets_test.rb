# frozen_string_literal: true

require "test/unit"
require "digest"

# Cloudflare とブラウザは .js と .css を4時間キャッシュする。index.html は毎回取り直されるので、
# 中身のハッシュを URL に付けておけば、配備した直後から新しいファイルが読まれる。
class StaticAssetsTest < Test::Unit::TestCase
  PUBLIC = File.expand_path("../public", __dir__)

  def test_index_refers_to_cached_assets_by_their_digest
    html = File.read(File.join(PUBLIC, "index.html"))
    %w[styles.css boot.js].each do |name|
      digest = Digest::SHA256.file(File.join(PUBLIC, name)).hexdigest[0, 12]
      assert_include(html, %("/#{name}?v=#{digest}"), "#{name} を変えたら index.html の ?v= を #{digest} にする")
    end
  end
end
