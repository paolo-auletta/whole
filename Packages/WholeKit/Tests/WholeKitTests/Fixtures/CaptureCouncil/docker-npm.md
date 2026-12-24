# Check the application

Run the checks in the web container once it starts.

docker compose exec web npm run lint\
docker compose exec web npm run test\
docker compose exec web npm run build

Open the dashboard after the checks complete.
