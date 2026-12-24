# Log review

Run the following commands to collect status and failure messages.

grep 'the server is ready' app.log | tee ready.log\
grep 'the server is offline' app. log | tee offline.log

echo 'the server is ready' | tee ready.log\
echo 'the server is offline' | tee offline.log

grep 'the server is ready' app.log | tee ready.log\
echo 'the server is offline' | tee offline.log
