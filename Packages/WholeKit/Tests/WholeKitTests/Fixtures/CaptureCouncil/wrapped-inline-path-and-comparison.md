# Configuration

The application reads its configuration from /etc/whole/settings.yaml at startup and creates a new file if one does not exist.

If the number of records is < 100, fetch the collection by sending a request to the server and use the cursor from the response to load the next page.

To turn on verbose output, run the command with the --verbose flag when starting the program through the shell or through your editor.
