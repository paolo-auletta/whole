# Install the service

1. Install the dependencies.

   brew update\
   brew install redis

   1. Wait until Homebrew finishes updating.
   2. Check for errors.
2. Start the service.

   brew services start redis\
   redis-cli ping

   1. Wait for the connection.
   2. Verify the result.