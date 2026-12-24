# Install the command line tools

Run the following commands in Terminal to install the package, enable its background service, and verify that it is listening.

brew install redis\
brew services start redis\
redis-cli ping

If the service is running, the final command prints PONG. You can now connect your application to the new local instance.

## Remove the service

Run this command to stop the service before uninstalling the package.

brew services stop redis\
brew uninstall redis