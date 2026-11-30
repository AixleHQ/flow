A new migration's version is the output of `date -u +%Y%m%d%H%M%S` (or `bin/rails generate
migration` in the `web` container), run when you create the file. Never type a version.
If you have just written a migration with a typed version, rename the file now.
