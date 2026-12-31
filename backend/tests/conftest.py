"""La suite de tests s'annonce comme l'environnement TEST.

Sans ce fichier, les tests héritaient du `.env` du poste : ils tournaient en
« dev », avec les clés et les URI de la machine. Deux conséquences — un test
pouvait passer chez l'un et échouer chez l'autre, et « l'environnement TEST »
n'existait que sur le papier.

Les variables sont posées avant tout import de `app.core.config`, car
pydantic-settings fait primer l'environnement sur le fichier `.env`.
"""
import os

os.environ["ENV"] = "test"
os.environ["MONGO_URI"] = "mongodb://localhost:27017"
os.environ["MONGO_DB"] = "lamssa_test"
os.environ["SMS_PROVIDER"] = "console"
# Aucun test ne doit pouvoir appeler une API payante, même par accident.
os.environ["ANTHROPIC_API_KEY"] = ""
os.environ["GEMINI_API_KEY"] = ""
