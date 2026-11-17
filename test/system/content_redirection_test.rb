require "application_system_test_case"
require 'rdf/ntriples'
require 'webmock/minitest'

class ContentRedirectionTest < ApplicationSystemTestCase
  def setup
    WebMock.disable!

    @sty_url = root_url + 'ontologies/STY'
    @ontology_portal_uri = 'div.field-container p.field-description_text'
    modal_title = I18n.t('ontologies.htaccess_modal_title', acronym: 'STY')
    @htaccess_button = "a[data-show-modal-title-value=\"#{modal_title}\"]"
    @redirection_modal = 'div#redirection_rules_modal'
    @htaccess_code = 'div.htacess-code-container'
    @nginx_code = 'div.nginx-code-container'
    @contact_support_button = 'div.contact-support'

    @generate_portal_link_button = 'span#generate_portal_link'
    @accordion_concept_details = '.dropdown-title-bar[data-target="#accordion-concept-details"]'

    @resource_div_formats = 'div#content_resource_formats'
    @json_response = fixtures(:ontologies)["resource_content_formats"].json
    @xml_response = fixtures(:ontologies)["resource_content_formats"].xml.strip
    @ntriples_response = fixtures(:ontologies)["resource_content_formats"].ntriples.strip
    @turtle_response = fixtures(:ontologies)["resource_content_formats"].turtle.strip
  end

  test "go to STY ontology page and test the htaccess button" do
    visit @sty_url
    assert_selector @ontology_portal_uri, text: $SITE + ' URI'
    assert_selector @htaccess_button
    find(@htaccess_button).click
    assert_selector(@redirection_modal, visible: true, wait: 10)
    assert_selector @htaccess_code
    assert_selector @nginx_code
    assert_selector @contact_support_button
    find('button[data-action="turbo-modal#hide"]').click
  end

  test "go to STY ontology classes page and test the different format of resource" do
    visit @sty_url
    click_link('Classes')
    assert_selector(@generate_portal_link_button, visible: true, wait: 10)
    generated_uri = find(@generate_portal_link_button + " .clipboard.d-flex.align-items-center").find('div[data-clipboard-target="content"]', visible: :all).native.attribute('innerHTML').strip
    assert_equal "#{$UI_URL.chomp('/')}/ontologies/STY/T071", generated_uri
    find(@generate_portal_link_button, visible: :all).click
    assert_selector(@accordion_concept_details, visible: true, wait: 10)
    find(@accordion_concept_details, visible: :all).click
    assert_selector(@resource_div_formats, visible: true)

    # test formats content
    ["json", "xml", "ntriples", "turtle"].each do |format|
      find("a#resource_content_#{format}", visible: true).click
      assert_selector("div#resource_content_modal", visible: true, wait: 10)
      content = find("div#resource_content_modal pre code", visible: true).text.strip
      case format
      when "json"
        assert_equal @json_response, JSON.parse(content)
      when "xml"
        assert_equal normalized_rdf_xml(@xml_response), normalized_rdf_xml(content)
      when "ntriples"
        expected = RDF::NTriples::Reader.new(@ntriples_response, validate: true).to_a
        actual = RDF::NTriples::Reader.new(content, validate: true).to_a
        assert_equal expected.to_set, actual.to_set
      when "turtle"
        assert_equal @turtle_response, content
      end
      find('button.close[data-action="turbo-modal#hide"]').click
    end
  end

  private

  def normalized_rdf_xml(xml)
    document = Nokogiri::XML(xml) { |config| config.strict.noblanks }
    # RDF properties of these fixture subjects are unordered.
    document.xpath('//*[@rdf:about]', 'rdf' => 'http://www.w3.org/1999/02/22-rdf-syntax-ns#').each do |subject|
      subject.element_children.sort_by(&:to_xml).each { |property| subject.add_child(property) }
    end
    document.canonicalize
  end
end
