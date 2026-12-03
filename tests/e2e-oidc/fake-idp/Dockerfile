# the identity provider of the tests that need tokens Authentik never issues, run as an unprivileged user
FROM python:slim
RUN pip install --no-cache-dir cryptography
RUN useradd --create-home idp
WORKDIR /idp
COPY server.py ./
USER idp
CMD ["python", "server.py"]
