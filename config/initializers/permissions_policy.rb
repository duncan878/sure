# Be sure to restart your server when you modify this file.
#
# Define an application-wide HTTP permissions policy. For further
# information see: https://developers.google.com/web/updates/2018/06/feature-policy
#
# Receipt capture uses the camera on the same origin. Other device APIs remain
# disabled.
#
# WebAuthn/passkeys (app/javascript/controllers/webauthn_*_controller.js) are
# deliberately NOT restricted here: this Rails version's PermissionsPolicy
# DIRECTIVES list (action_dispatch/http/permissions_policy.rb) doesn't include
# publickey-credentials-get/-create, so there's no directive to set — leaving
# it unlisted keeps the browser default (allowed), which is what passkey
# login/registration needs. Do not add those directive names here; Rails
# raises NoMethodError for any symbol outside its fixed DIRECTIVES map.
#
# Rails only sends this policy as the legacy Feature-Policy header, which
# Firefox and Safari ignore, so send matching Permissions-Policy directives.
disabled_features = %i[microphone geolocation usb payment fullscreen]

Rails.application.config.permissions_policy do |policy|
  policy.camera :self
  disabled_features.each { |feature| policy.public_send(feature, :none) }
end

Rails.application.config.action_dispatch.default_headers["Permissions-Policy"] =
  ([ "camera=(self)" ] + disabled_features.map { |feature| "#{feature}=()" }).join(", ")
