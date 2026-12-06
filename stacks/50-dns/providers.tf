# The Cloudflare API token is read from the environment, never from a variable
# or the state — export it before plan/apply:
#
#   export CLOUDFLARE_API_TOKEN=****   # or TF_VAR-free; the provider reads it directly
#
# Scope the token narrowly in the Cloudflare dashboard:
#   Permissions: Zone > DNS > Edit  (and Zone > Zone > Read)
#   Zone Resources: Include > Specific zone > urbani.io
# That is all this stack needs. Do not use a Global API Key.
provider "cloudflare" {}
