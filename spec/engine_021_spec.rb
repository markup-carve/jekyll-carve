# frozen_string_literal: true

require "jekyll-carve"

RSpec.describe Jekyll::Carve::Converter do
  it "renders the 0.2.1 arrow spellings through the Ruby binding" do
    html = described_class.new({}).convert("<=> <==> ---> <--- <---> ===> <=== <===>\n")
    expect(html).to include("<p>&lt;=&gt; ⇔ ⟶ ⟵ ⟷ ⟹ ⟸ ⟺</p>")
  end
end
