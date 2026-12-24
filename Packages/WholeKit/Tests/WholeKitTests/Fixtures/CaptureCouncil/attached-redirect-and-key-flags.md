# Attached redirects and key flags

To generate the report from all events in the build first run\
echo this is "a test" >>"report.txt"\
then inspect the report.

To generate the report from all events in the build first run\
echo this is "a test" | "My Tool/sort" report.txt\
then inspect the report.

To generate the report from all events in the build first run\
echo this is "a test" | sort --key=2\
then inspect the report.

git status --short --branch --untracked-files\
then inspect the report.