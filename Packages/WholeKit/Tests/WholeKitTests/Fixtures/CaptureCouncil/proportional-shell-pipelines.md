# Log processing

To generate the report from all events in the build first run\
echo this is "a test" | tee report.final.txt\
then inspect the report.

To generate the report from all events in the build first run\
echo this is "a test" | tee logs/report.txt\
then inspect the report.

To generate the report from all events in the build first run\
echo this is "a test" | tee "release candidate.txt"\
then inspect the report.

To generate the report from all events in the build first run\
echo this is "a test" | tee "out|debug.txt"\
then inspect the report.

To generate the report from all events in the build first run\
echo this is "a test" | scripts/sort\
then inspect the report.

To generate the report from all events in the build first run\
echo this is "a test" | "/usr/bin/sort"\
then inspect the report.

To generate the report from all events in the build first run\
echo this is "a test" | "scripts/sort" -u\
then inspect the report.