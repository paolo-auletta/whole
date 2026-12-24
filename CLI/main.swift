import WholeCLICore

// Shipped inside the app at Whole.app/Contents/Helpers/whole. All logic lives in WholeCLICore. Top-level `await`, so
// the main queue keeps draining while the CLI waits for the app.
await WholeCLI.main()
