# Quick start

Prepare your local environment for the new build.

CC=gcc make all

This compiles the service and prepares its dependencies for use in development.

CFLAGS=-02 make all

Run the command above to build an optimized copy on your machine.

PATH=/tmp/bin make test

Run the automated checks with the local toolchain. This may take a few minutes.

F0O=development npm start

Open the web interface to check that the application started successfully.

## Next steps

See the deployment guide for the full list of available settings.
