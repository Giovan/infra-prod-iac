brew install awscli libpq && brew link --force libpq
brew install --cask session-manager-plugin

cat aws-config.ini >> ~/.aws/config     # from the kit

./qa-db login          # opens the browser, once a day
./qa-db check          # must end with OK
./qa-db psql primary   # tunnel + psql, closes itself on quit

For pgAdmin or DBeaver: ./qa-db tunnel primary in one terminal, then ./qa-db gui primary prints the exact fields. Host 127.0.0.1, port 15432, database appdb, SSL mode require, and no SSH tunnel configured in the client — there is no SSH here.

The one thing that will generate support questions: qa-db defaults the Postgres user to their laptop's whoami, not their Identity Center username. Unless their machine login happens to be arturo_lara, they need export PGUSER=<the role you created>. Say it when you hand over the password and you will not hear about it again.

export AWS_PROFILE=urbani-qa
make db-user NAME=arturo_villalobos DB=primary MODE=readonly