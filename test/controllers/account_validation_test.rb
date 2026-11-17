require 'test_helper'
require 'minitest/mock'

class AccountValidationTest < ActiveSupport::TestCase
  test 'registration accepts omitted or blank optional ORCID and checks supplied values' do
    controller = UsersController.new
    values = {email: 'fixture@example.test', username: 'fixtureuser', password: 'password',
              password_confirmation: 'password', terms_and_conditions: true}
    controller.stub(:using_captcha?, false) do
      [nil, '', '0000-0000-0000-0001'].each do |orcid|
        assert_empty controller.send(:validate, values.merge(orcidId: orcid))
      end
      ['invalid', '0000-0000-0000-0001-extra'].each do |orcid|
        assert_includes controller.send(:validate, values.merge(orcidId: orcid)), I18n.t('users.validate_orcid')
      end
    end
  end

  test 'password and provider login reject unsuccessful authentication responses' do
    controller = LoginController.new
    [nil, false, [], 'invalid response', OpenStruct.new(status: 401, error: 'Unauthorized'),
     OpenStruct.new(errors: ['Invalid password']), OpenStruct.new].each do |response|
      refute controller.send(:authenticated_user?, response)
    end
    assert controller.send(:authenticated_user?, OpenStruct.new(username: 'fixtureuser', apikey: 'synthetic-token'))
  end

  test 'authentication API errors never enter the password or provider session' do
    [:create, :create_omniauth].each do |action|
      controller = LoginController.new
      controller.set_request!(ActionDispatch::TestRequest.create)
      controller.params = ActionController::Parameters.new(user: {username: 'fixtureuser', password: 'password'},
                                                          provider: 'fixture')
      controller.request.env['omniauth.auth'] = OpenStruct.new(credentials: OpenStruct.new(token: 'synthetic-token'))
      login_session = {}
      controller.define_singleton_method(:session) { login_session }
      rendered = nil
      unauthorized = OpenStruct.new(status: 401, error: 'Unauthorized')
      controller.stub(:login, ->(*) { flunk 'An API error was accepted as a user' }) do
        controller.stub(:render, ->(*args, **options) { rendered = args.first || options }) do
          controller.helpers.stub(:omniauth_token_provider, 'fixture') do
            LinkedData::Client::Models::User.stub(:authenticate, unauthorized) do
              LinkedData::Client::HTTP.stub(:post, unauthorized) { controller.public_send(action) }
            end
          end
        end
      end
      assert_nil login_session[:user]
      assert_equal({action: 'index'}, rendered)
    end
  end
end
